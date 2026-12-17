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

    /// The anonymous credential opencode's own CLI falls back to when no
    /// real API key is configured. Using it needs no account at all —
    /// it's hardcoded in opencode's source, not a secret issued per user.
    static let publicAPIKey = "public"

    let apiKey: String
    private let session: URLSession

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.session = session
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

    private struct ModelsResponse: Decodable {
        let data: [ZenModel]
    }

    func listModels() async throws -> [ZenModel] {
        var request = URLRequest(url: Self.baseURL.appendingPathComponent("v1/models"))
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(response, data: data)
        // Tolerate either `{ "data": [...] }` or a bare array, since this
        // isn't a formally versioned endpoint.
        let models: [ZenModel]
        if let wrapped = try? JSONDecoder().decode(ModelsResponse.self, from: data) {
            models = wrapped.data
        } else {
            models = (try? JSONDecoder().decode([ZenModel].self, from: data)) ?? []
        }
        // Anonymous ("public") access only ever works for free models —
        // same restriction opencode's own CLI applies client-side when
        // it's using this same fallback credential.
        guard isAnonymous else { return models }
        return models.filter { $0.free == true }
    }

    // MARK: Chat completions (streaming)

    /// One SSE-streamed OpenAI-compatible delta chunk.
    enum StreamEvent {
        case textDelta(String)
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
                    var request = URLRequest(url: Self.baseURL.appendingPathComponent("openai/v1/chat/completions"))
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
                        guard let data = event.data.data(using: .utf8),
                              let chunk = try? JSONDecoder().decode(ChatStreamChunk.self, from: data),
                              let choice = chunk.choices.first else { return }

                        if let content = choice.delta.content, !content.isEmpty {
                            continuation.yield(.textDelta(content))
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

    static func system(_ text: String) -> ZenChatMessage { .init(role: "system", content: text) }
    static func user(_ text: String) -> ZenChatMessage { .init(role: "user", content: text) }
    static func assistant(_ text: String?, toolCalls: [ZenToolCallRef]? = nil) -> ZenChatMessage {
        .init(role: "assistant", content: text, tool_calls: toolCalls)
    }
    static func toolResult(id: String, text: String) -> ZenChatMessage {
        .init(role: "tool", content: text, tool_call_id: id)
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

    var errorDescription: String? {
        switch self {
        case .server(429, let message):
            let detail = message.map { " (\($0))" } ?? ""
            return "Rate limited by the server — this free model has a shared usage limit. Wait a bit and try again, or switch models in a new session.\(detail)"
        case .server(let status, let message):
            return message ?? "The server returned an error (\(status))."
        case .unauthorized:
            return "That API key was rejected. Check it in Settings."
        }
    }
}
