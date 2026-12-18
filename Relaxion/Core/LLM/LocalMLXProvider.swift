import Foundation
import MLXLMCommon

/// `LLMProvider` backed by a real LLM running entirely on-device via
/// MLX (Apple Silicon GPU, Metal). Weights are downloaded once from
/// Hugging Face by `LocalModelStore` and then inference is fully
/// local — no network, no API key, no server.
///
/// Tool calling uses MLX's native support (`ChatSession` in
/// mlx-swift-lm parses the model's tool calls and hands them to
/// `toolDispatch`), so the same GitHub tools available to cloud
/// models are executed here too; results are fed back into the same
/// on-device conversation until the model answers in plain text.
struct LocalMLXProvider: LLMProvider {
    let store: LocalModelStore
    let hubID: String

    func streamTurn(
        systemPrompt: String,
        messages: [ChatMessage],
        tools: [ToolDefinition],
        executeTool: @escaping @Sendable (ToolCallRequest) async -> ToolExecutionResult,
        onEvent: @escaping @Sendable (ProviderEvent) async -> Void
    ) async throws {
        guard let last = messages.last else { return }
        let prompt = last.content ?? ""
        let history = Self.chatHistory(messages.dropLast())

        let container = try await store.container(for: hubID)
        let roundGuard = ToolRoundGuard()

        let session = ChatSession(
            container,
            instructions: systemPrompt,
            history: history,
            generateParameters: GenerateParameters(maxTokens: 4096, temperature: 0.4),
            tools: tools.map { Self.toolDefinition($0).schema },
            toolDispatch: { call in
                try await roundGuard.next()
                let request = ToolCallRequest(
                    id: UUID().uuidString,
                    name: call.function.name,
                    argumentsJSON: Self.argumentsJSON(call.function.arguments)
                )
                await onEvent(.toolCallStarted(request))
                let result = await executeTool(request)
                await onEvent(.toolCallFinished(id: request.id, succeeded: result.succeeded, summary: result.summary))
                return result.summary
            }
        )

        for try await chunk in session.streamResponse(to: prompt) {
            await onEvent(.textDelta(chunk))
        }
    }

    // MARK: Conversion helpers

    /// Replays persisted history into MLX chat messages. Past
    /// assistant tool calls can't be represented exactly
    /// (`Chat.Message` carries text + role only), so they degrade to
    /// their text part followed by `tool` messages carrying each
    /// recorded result — the on-device model still sees what was
    /// done and what came back.
    private static func chatHistory(_ messages: ArraySlice<ChatMessage>) -> [Chat.Message] {
        var history: [Chat.Message] = []
        for message in messages {
            switch message.role {
            case "system":
                continue // handled via the session's `instructions`
            case "user":
                history.append(.user(message.content ?? ""))
            case "assistant":
                if let text = message.content, !text.isEmpty {
                    history.append(.assistant(text))
                }
            case "tool":
                history.append(.tool(message.content ?? ""))
            default:
                history.append(.init(role: .user, content: message.content ?? ""))
            }
        }
        return history
    }

    private struct UnusedArguments: Codable {
        // `Tool<Input, Output>` needs *some* Codable input type to
        // build a schema from; the actual dispatch happens through
        // `ChatSession.toolDispatch`, so this handler never runs.
    }

    private static func toolDefinition(_ tool: ToolDefinition) -> Tool<UnusedArguments, String> {
        Tool<UnusedArguments, String>(
            name: tool.name,
            description: tool.description,
            parameters: tool.parameters.map { parameter -> ToolParameter in
                let type: ToolParameterType = parameter.type == .integer ? .int : .string
                return parameter.required
                    ? .required(name: parameter.name, type: type, description: parameter.description)
                    : .optional(name: parameter.name, type: type, description: parameter.description)
            },
            handler: { _ in "" }
        )
    }

    private static func argumentsJSON(_ arguments: [String: JSONValue]) -> String {
        let object = arguments.mapValues { $0.anyValue }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}
