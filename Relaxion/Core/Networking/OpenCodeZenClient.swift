import Foundation

/// Talks to OpenCode Zen — opencode's own hosted inference gateway at
/// `https://opencode.ai/inference/...` — rather than a self-hosted
/// opencode server. This is what makes Relaxion's model access "native":
/// the agent loop running on the phone (`AgentEngine`) calls this
/// directly; there's no desktop opencode process in the loop at all.
///
/// Zen's free chat models (DeepSeek V4.1 Flash Free, Big Pickle, etc.)
/// speak the OpenAI-compatible `/v1/chat/completions` shape at
/// `https://opencode.ai/inference/openai/v1/chat/completions`, authenticated
/// with `Authorization: Bearer <key>`. opencode's own CLI uses these free
/// models with no sign-in at all: when no real credential is configured,
/// it sends the literal string `"public"` as the bearer token (see
/// `packages/core/src/plugin/provider/opencode.ts` in anomalyco/opencode)
/// and restricts itself to zero-cost models. Relaxion mirrors that
/// exactly via `publicAPIKey` below, so signing in with a real OpenCode
/// account is purely optional — only needed to unlock paid models.
struct OpenCodeZenClient {
    static let baseURL = URL(string: "https://opencode.ai/inference")!

    /// Full chat-completions endpoint for OpenCode Zen. Custom
    /// OpenAI-compatible providers (Settings → Providers) pass their
    /// own endpoint through the initializer instead.
    static let zenEndpoint = URL(string: "https://opencode.ai/inference/openai/v1/chat/completions")!

    /// The anonymous credential opencode's own CLI falls back to when no
    /// real API key is configured. Using it needs no account at all —
    /// it's hardcoded in opencode's source, not a secret issued per user.
    static let publicAPIKey = "public"

    let apiKey: String
    /// Full `/chat/completions` URL this client posts to.
    let endpoint: URL
    private let session: URLSession

    init(apiKey: String, session: URLSession = .shared, endpoint: URL = OpenCodeZenClient.zenEndpoint) {
        self.apiKey = apiKey
        self.session = session
        self.endpoint = endpoint
    }

    /// True when this client is using the anonymous "public" credential
    /// rather than a real signed-in key. Callers use this to restrict the
    /// model list to free models only, mirroring opencode's own
    /// `cost.input > 0` disable check for the signed-out path.
    var isAnonymous: Bool { apiKey == Self.publicAPIKey }

    // MARK: Models

    struct ZenModel: Decodable, Identifiable, Hashable {
        let id: String
        let name: String?
        /// Zen marks time-limited/no-cost models; Relaxion surfaces this
        /// as a "Free" badge in the model picker rather than hiding paid
        /// ones outright, in case the user adds credits later.
        let free: Bool?

        var displayName: String { name ?? id }
    }

    /// There is no live "list models" endpoint on OpenCode Zen — opencode's
    /// own CLI doesn't call one either. It bundles a static catalog inside
    /// its npm package (`packages/ai/src/providers/catalog/opencode.json`
    /// in anomalyco/opencode) and ships a new one with each release.
    /// Relaxion mirrors that: `Self.bundledModels` below is that same
    /// catalog's zero-cost, OpenAI-chat-completions-shaped entries (the
    /// shape `streamChatCompletion` actually speaks), hand-copied from the
    /// source file. `listModels()` used to call a `v1/models` path that
    /// simply doesn't exist, which is why it always failed with "Couldn't
    /// load models" — key or no key.
    func listModels() async throws -> [ZenModel] {
        guard !isAnonymous else { return Self.bundledModels }
        // A signed-in key can see paid models too; there's still no list
        // endpoint, so surface the same bundled catalog and let the user
        // type a model id Zen supports if they want something not listed
        // here yet.
        return Self.bundledModels
    }

    /// Free (`cost.input == 0 && cost.output == 0`), chat-completions-shape
    /// model ids from opencode's bundled catalog, as of the commit this
    /// was copied from (anomalyco/opencode @ a73cac4). This list will go
    /// stale as opencode ships new models — there's no way to avoid that
    /// without a live catalog endpoint, which doesn't exist.
    static let bundledModels: [ZenModel] = [
        "beam-free", "big-pickle", "cat-jam-free", "deepseek-v4-flash-free",
        "deepseek-v4.1-flash-free", "exo-free", "fledge-alpha-free",
        "flint-40b-free", "flint-v1.1-free", "glm-4.7-free", "glm-5-free",
        "glm-5.3-flash-free", "hy3-free", "hy3-preview-free",
        "hy4-flash-free", "iceman-free", "inkling-2-small-free",
        "kimi-k2.5-free", "laguna-s-2.1-free", "ling-2.6-flash-free",
        "ling-3.0-flash-fin-free", "ling-3.0-flash-free", "ling-3.0-tiny-free",
        "ling-3.1-flash-free", "ll-alpha-free", "longcat-2.0-free",
        "longcat-2.5-free", "longcat-2.5-preview-free", "mimo-v2-flash-free",
        "mimo-v2-omni-free", "mimo-v2-pro-free", "mimo-v2.5-free",
        "mimo-v2.6-flash-free", "minimax-m3.1-flash-free",
        "nemotron-3-super-free", "nemotron-3-ultra-free",
        "nemotron-3.5-lightning-free", "nemotron-3.5-super-vl-free",
        "north-mini-code-free", "pulse-alpha-free", "ring-2.6-1t-free",
        "seaglass-alpha-free", "space-bunny-free", "step-5-preview-free",
        "tidepool-alpha-free", "trinity-large-preview-free", "x-preview-f-free",
    ].map { ZenModel(id: $0, name: nil, free: true) }

    // MARK: Chat completions (streaming)

    /// One SSE-streamed OpenAI-compatible delta chunk.
    enum StreamEvent {
        case textDelta(String)
        /// A reasoning-model's inline chain-of-thought, streamed under
        /// `delta.reasoning` instead of `delta.content` (DeepSeek R1 and
        /// other free OpenRouter variants do this). Kept separate so
        /// callers can show it as a distinct "thinking" aside rather than
        /// mixing it into the visible reply.
        case reasoningDelta(String)
        case toolCallDelta(index: Int, id: String?, name: String?, argumentsDelta: String?)
        case finished(reason: String?)
    }

    /// Streams a chat completion for `messages` against `model` as an
    /// `AsyncThrowingStream`, so the caller (`AgentEngine.streamOnce`)
    /// consumes events one at a time with `for try await` — no callback
    /// crossing actor boundaries, so event order (text deltas, tool-call
    /// deltas, the final `finished`) is exactly the order they arrived
    /// over the wire. Tool definitions are passed through verbatim as
    /// OpenAI-style function specs (`AgentEngine` builds them) so Zen's
    /// free models — most of which support tool calling — can request a
    /// git operation instead of only describing one in prose.
    func streamChatCompletion(
        model: String,
        messages: [ZenChatMessage],
        tools: [ZenToolSpec]
    ) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: endpoint)
                    request.httpMethod = "POST"
                    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let body = ChatRequest(model: model, messages: messages, stream: true, tools: tools.isEmpty ? nil : tools)
                    request.httpBody = try JSONEncoder().encode(body)

                    let sse = SSEClient()
                    try await sse.connect(request, session: session) { event in
                        guard event.data != "[DONE]" else {
                            continuation.yield(.finished(reason: nil))
                            return
                        }
                        guard let data = event.data.data(using: .utf8) else { return }
                        guard let chunk = try? JSONDecoder().decode(ChatStreamChunk.self, from: data),
                              let choice = chunk.choices.first else {
                            // Some OpenAI-compatible gateways (OpenRouter among
                            // them) answer with HTTP 200 and then put an error
                            // *inside* the SSE stream instead of a non-2xx
                            // status — e.g. "no instance available" or
                            // "provider returned error" partway through. Left
                            // unhandled, that chunk just fails to decode and
                            // is silently dropped, so the turn ends with no
                            // text and no error at all. Surface it instead.
                            if let message = Self.extractInlineErrorMessage(from: data) {
                                continuation.finish(throwing: APIError.streamError(message))
                            }
                            return
                        }

                        if let content = choice.delta.content, !content.isEmpty {
                            continuation.yield(.textDelta(content))
                        }
                        // Reasoning-model deltas (DeepSeek R1 and others free
                        // on OpenRouter stream their thinking here before any
                        // `content`). Show it rather than silently waiting —
                        // a model that only gets to finish its reasoning
                        // before hitting a length/stop cutoff would otherwise
                        // produce a turn with no visible output whatsoever.
                        if let reasoning = choice.delta.reasoning, !reasoning.isEmpty {
                            continuation.yield(.reasoningDelta(reasoning))
                        }
                        for call in choice.delta.tool_calls ?? [] {
                            continuation.yield(.toolCallDelta(
                                index: call.index,
                                id: call.id,
                                name: call.function?.name,
                                argumentsDelta: call.function?.arguments
                            ))
                        }
                        if let reason = choice.finish_reason {
                            continuation.yield(.finished(reason: reason))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct ChatRequest: Encodable {
        let model: String
        let messages: [ZenChatMessage]
        let stream: Bool
        let tools: [ZenToolSpec]?
    }

    private struct ChatStreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let reasoning: String?
                let tool_calls: [ToolCallDelta]?
            }
            struct ToolCallDelta: Decodable {
                let index: Int
                let id: String?
                let function: FunctionDelta?
                struct FunctionDelta: Decodable {
                    let name: String?
                    let arguments: String?
                }
            }
            let delta: Delta
            let finish_reason: String?
        }
        let choices: [Choice]
    }

    /// Parses an SSE `data:` line that failed to decode as a normal
    /// completion chunk, looking for the JSON error shapes OpenAI-compatible
    /// gateways commonly smuggle into an otherwise-200 stream:
    /// `{"error":{"message":...}}`, `{"error":"..."}`, `{"message":...}`.
    private static func extractInlineErrorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
        if let error = object["error"] as? String { return error }
        if let message = object["message"] as? String { return message }
        return nil
    }

    private static func checkStatus(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8)
            throw APIError.server(status: http.statusCode, message: message)
        }
    }
}

/// OpenAI-compatible chat message, including the `tool` role used to feed
/// a tool call's result back to the model.
struct ZenChatMessage: Encodable {
    let role: String // "system" | "user" | "assistant" | "tool"
    var content: String?
    var tool_call_id: String?
    var tool_calls: [ZenToolCallRef]?
    /// Vision attachments as `data:image/jpeg;base64,...` URLs.
    /// Only meaningful on user messages; encoded below as
    /// OpenAI-style `image_url` content parts alongside the text.
    var images: [String]? = nil

    static func system(_ text: String) -> ZenChatMessage { .init(role: "system", content: text) }
    static func user(_ text: String) -> ZenChatMessage { .init(role: "user", content: text) }
    static func assistant(_ text: String?, toolCalls: [ZenToolCallRef]? = nil) -> ZenChatMessage {
        .init(role: "assistant", content: text, tool_calls: toolCalls)
    }
    static func toolResult(id: String, text: String) -> ZenChatMessage {
        .init(role: "tool", content: text, tool_call_id: id)
    }

    private enum CodingKeys: String, CodingKey {
        case role, content, tool_call_id, tool_calls
    }

    private struct ContentPart: Encodable {
        let type: String // "text" | "image_url"
        var text: String?
        var image_url: ImageURL?

        struct ImageURL: Encodable { let url: String }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if role == "user", let images, !images.isEmpty {
            var parts: [ContentPart] = []
            if let content, !content.isEmpty {
                parts.append(.init(type: "text", text: content))
            }
            for url in images {
                parts.append(.init(type: "image_url", image_url: .init(url: url)))
            }
            try container.encode(parts, forKey: .content)
        } else if let content {
            try container.encode(content, forKey: .content)
        }
        try container.encodeIfPresent(tool_call_id, forKey: .tool_call_id)
        try container.encodeIfPresent(tool_calls, forKey: .tool_calls)
    }
}

struct ZenToolCallRef: Encodable {
    let id: String
    let type = "function"
    let function: Function
    struct Function: Encodable { let name: String; let arguments: String }
}

/// OpenAI-style function/tool spec, built from `AgentEngine.Tool`.
struct ZenToolSpec: Encodable {
    let type = "function"
    let function: Function
    struct Function: Encodable {
        let name: String
        let description: String
        let parameters: JSONSchema
    }
}

/// Minimal JSON Schema builder — just enough to describe this app's
/// handful of git-operation tool parameters, not a general-purpose schema
/// library.
struct JSONSchema: Encodable {
    let type = "object"
    var properties: [String: Property]
    var required: [String]

    struct Property: Encodable {
        let type: String
        let description: String
    }
}

enum APIError: LocalizedError {
    case server(status: Int, message: String?)
    case unauthorized
    /// An error payload found inside an otherwise-200 SSE stream, rather
    /// than a non-2xx HTTP status — see `extractInlineErrorMessage`.
    case streamError(String)

    var errorDescription: String? {
        switch self {
        case .server(429, let message):
            let detail = message.map { " (\($0))" } ?? ""
            return "Rate limited by the server — this free model has a shared usage limit. Wait a bit and try again, or switch models in a new session.\(detail)"
        case .server(let status, let message):
            return message ?? "The server returned an error (\(status))."
        case .unauthorized:
            return "That API key was rejected. Check it in Settings."
        case .streamError(let message):
            return message
        }
    }
}
