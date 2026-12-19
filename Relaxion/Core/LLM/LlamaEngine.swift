import Foundation
import LlamaSwift

enum LlamaError: LocalizedError {
    case loadFailed
    case samplerInitFailed
    case promptTooLong(tokens: Int, limit: Int)
    case decodeFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .loadFailed:
            return "Couldn't load the on-device (llama.cpp) model. The downloaded file may be incomplete — delete it in Settings and download again."
        case .samplerInitFailed:
            return "Couldn't initialise the on-device model's sampler."
        case .promptTooLong(let tokens, let limit):
            return "This conversation is too long for the on-device model (\(tokens) tokens over a \(limit)-token context). Start a new session with a shorter history, or use a cloud model."
        case .decodeFailed(let code):
            return "The on-device model failed while generating (llama_decode returned \(code))."
        }
    }
}

/// Thin `actor` over the llama.cpp C API (via `mattt/llama.swift`,
/// llama.cpp v1.0.0/b12359) — load a GGUF file once, then generate
/// with a fresh KV cache per call (the provider re-renders the full
/// prompt each round, like the Zen/MLX paths).
///
/// GPU layers are the caller's choice: on pre-A14 devices the store
/// passes 0 (pure CPU — llama.cpp's Metal kernels need `apple7`, and
/// forcing them on A12 crashes inside the Metal compiler), on A14+
/// it passes "all layers".
actor LlamaEngine {
    private let path: String
    private let gpuLayers: Int32
    private var handle: Handle?

    static let contextLength = 8192
    private static let batchSize = 512
    private static let maxOutputTokens = 2048

    init(path: String, gpuLayers: Int32) {
        self.path = path
        self.gpuLayers = gpuLayers
    }

    /// Owns the C pointers and frees them exactly once, in order
    /// (context before model), when the engine goes away.
    private final class Handle: @unchecked Sendable {
        let model: OpaquePointer
        let ctx: OpaquePointer
        let vocab: OpaquePointer
        let chatTemplate: String?

        init(model: OpaquePointer, ctx: OpaquePointer, vocab: OpaquePointer, chatTemplate: String?) {
            self.model = model
            self.ctx = ctx
            self.vocab = vocab
            self.chatTemplate = chatTemplate
        }

        deinit {
            llama_free(ctx)
            llama_model_free(model)
        }
    }

    private func loadIfNeeded() throws -> Handle {
        if let handle { return handle }

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = gpuLayers
        guard let model = llama_model_load_from_file(path, modelParams) else {
            throw LlamaError.loadFailed
        }

        var ctxParams = llama_context_default_params()
        ctxParams.n_ctx = UInt32(Self.contextLength)
        ctxParams.n_batch = UInt32(Self.batchSize)
        ctxParams.n_ubatch = UInt32(Self.batchSize)
        let threads = Int32(max(2, ProcessInfo.processInfo.activeProcessorCount - 2))
        ctxParams.n_threads = threads
        ctxParams.n_threads_batch = threads

        guard let ctx = llama_init_from_model(model, ctxParams) else {
            llama_model_free(model)
            throw LlamaError.loadFailed
        }

        let loaded = Handle(
            model: model,
            ctx: ctx,
            vocab: llama_model_get_vocab(model),
            chatTemplate: llama_model_chat_template(model, nil).map { String(cString: $0) }
        )
        handle = loaded
        return loaded
    }

    /// Generates one completion for `messages` (system prompt is
    /// prepended here), streaming decoded pieces to `onPiece` and
    /// returning the full text. Cancellation stops generation at the
    /// next token and returns whatever was produced.
    func generate(
        systemPrompt: String,
        messages: [(role: String, content: String)],
        onPiece: @Sendable (String) async -> Void
    ) async throws -> String {
        let loaded = try loadIfNeeded()
        let prompt = renderPrompt(systemPrompt: systemPrompt, messages: messages, template: loaded.chatTemplate)
        let tokens = tokenize(prompt, vocab: loaded.vocab)
        guard tokens.count < Self.contextLength else {
            throw LlamaError.promptTooLong(tokens: tokens.count, limit: Self.contextLength)
        }

        llama_memory_clear(llama_get_memory(loaded.ctx), true)

        var batch = llama_batch_init(Int32(Self.batchSize), 0, 1)
        defer { llama_batch_free(batch) }

        // Prefill in chunks; logits only for the very last prompt token.
        var pos: Int32 = 0
        var index = 0
        while index < tokens.count {
            if Task.isCancelled { return "" }
            let end = min(index + Self.batchSize, tokens.count)
            fillBatch(&batch, tokens: tokens, range: index..<end, startPos: pos, logitsOnLastTokenOfPrompt: tokens.count - 1)
            pos += Int32(end - index)
            batch.n_tokens = Int32(end - index)
            let rc = llama_decode(loaded.ctx, batch)
            guard rc == 0 else { throw LlamaError.decodeFailed(rc) }
            index = end
        }

        let sampler = try makeSampler()
        defer { llama_sampler_free(sampler) }

        var output = ""
        var pendingBytes = Data()
        let maxOutput = min(Self.maxOutputTokens, Self.contextLength - tokens.count)

        for _ in 0..<maxOutput {
            if Task.isCancelled { break }
            let token = llama_sampler_sample(sampler, loaded.ctx, -1)
            if llama_vocab_is_eog(loaded.vocab, token) { break }
            llama_sampler_accept(sampler, token)

            if let piece = detokenize(token, vocab: loaded.vocab) {
                pendingBytes.append(piece)
            }
            let text = Self.drainValidUTF8(&pendingBytes)
            if !text.isEmpty {
                output += text
                await onPiece(text)
            }

            fillBatch(&batch, tokens: [token], range: 0..<1, startPos: pos, logitsOnLastTokenOfPrompt: 0)
            pos += 1
            batch.n_tokens = 1
            let rc = llama_decode(loaded.ctx, batch)
            guard rc == 0 else { throw LlamaError.decodeFailed(rc) }
        }

        if !pendingBytes.isEmpty {
            let tail = String(decoding: pendingBytes, as: UTF8.self)
            output += tail
            await onPiece(tail)
        }
        return output
    }

    // MARK: Batch / sampler / token helpers

    private func fillBatch(
        _ batch: inout llama_batch,
        tokens: [llama_token],
        range: Range<Int>,
        startPos: Int32,
        logitsOnLastTokenOfPrompt: Int
    ) {
        for (offset, tokenIndex) in range.enumerated() {
            batch.token[offset] = tokens[tokenIndex]
            batch.pos[offset] = startPos + Int32(offset)
            batch.n_seq_id[offset] = 1
            if let seqIDs = batch.seq_id, let seqID = seqIDs[offset] {
                seqID[0] = 0
            }
            batch.logits[offset] = tokenIndex == logitsOnLastTokenOfPrompt ? 1 : 0
        }
    }

    private func makeSampler() throws -> UnsafeMutablePointer<llama_sampler> {
        guard let chain = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw LlamaError.samplerInitFailed
        }
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(40))
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.9, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_temp(0.4))
        llama_sampler_chain_add(chain, llama_sampler_init_dist(1234))
        return chain
    }

    private func tokenize(_ text: String, vocab: OpaquePointer) -> [llama_token] {
        var tokens = [llama_token](repeating: 0, count: max(16, text.utf8.count + 16))
        while true {
            let n = text.withCString { cString in
                llama_tokenize(vocab, cString, Int32(text.utf8.count), &tokens, Int32(tokens.count), false, true)
            }
            if n >= 0 {
                return Array(tokens[..<Int(n)])
            }
            let needed = Int(-n)
            guard needed > tokens.count else { return [] }
            tokens = [llama_token](repeating: 0, count: needed)
        }
    }

    private func detokenize(_ token: llama_token, vocab: OpaquePointer) -> Data? {
        var buffer = [CChar](repeating: 0, count: 256)
        var written = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if written < 0 {
            buffer = [CChar](repeating: 0, count: Int(-written))
            written = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        guard written > 0 else { return nil }
        return Data(buffer[..<Int(written)].map { UInt8(bitPattern: $0) })
    }

    /// Emits the longest valid UTF-8 prefix of `pending`, keeping any
    /// incomplete trailing sequence for the next token.
    private static func drainValidUTF8(_ pending: inout Data) -> String {
        var end = pending.count
        while end > 0 {
            if let text = String(bytes: Array(pending.prefix(end)), encoding: .utf8) {
                pending.removeFirst(end)
                return text
            }
            end -= 1
        }
        return ""
    }

    // MARK: Prompt rendering

    private func renderPrompt(
        systemPrompt: String,
        messages: [(role: String, content: String)],
        template: String?
    ) -> String {
        let all: [(role: String, content: String)] = [("system", systemPrompt)] + messages

        if let template,
           let rendered = Self.applyTemplate(template, messages: all) {
            return rendered
        }
        // Fallback: llama.cpp's template matcher only supports a fixed
        // list of templates; Qwen2.5's is plain ChatML, rendered by hand.
        var prompt = all.map { "<|im_start|>\($0.role)\n\($0.content)<|im_end|>\n" }.joined()
        prompt += "<|im_start|>assistant\n"
        return prompt
    }

    private static func applyTemplate(
        _ template: String,
        messages: [(role: String, content: String)]
    ) -> String? {
        // NSStrings stay alive in this scope, keeping their utf8String
        // pointers valid for the duration of the calls below.
        let bridged = messages.map { (role: NSString(string: $0.role), content: NSString(string: $0.content)) }
        let cMessages = bridged.map { llama_chat_message(role: $0.role.utf8String, content: $0.content.utf8String) }

        return template.withCString { cTemplate in
            cMessages.withUnsafeBufferPointer { cPtr in
                let needed = llama_chat_apply_template(
                    cTemplate, cPtr.baseAddress, cMessages.count, true, nil, 0
                )
                guard needed >= 0 else { return nil }
                let capacity = Int(needed) + 1
                var buffer = [CChar](repeating: 0, count: capacity)
                let written = buffer.withUnsafeMutableBufferPointer { bufPtr in
                    llama_chat_apply_template(
                        cTemplate, cPtr.baseAddress, cMessages.count, true, bufPtr.baseAddress, Int32(capacity)
                    )
                }
                guard written >= 0 else { return nil }
                let bytes = buffer[..<Int(written)].map { UInt8(bitPattern: $0) }
                return String(decoding: bytes, as: UTF8.self)
            }
        }
    }
}
