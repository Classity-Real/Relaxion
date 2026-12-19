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

        var splitter = ThinkTagSplitter()
        for try await chunk in session.streamResponse(to: prompt) {
            for piece in splitter.push(chunk) {
                await onEvent(piece)
            }
        }
        for piece in splitter.flush() {
            await onEvent(piece)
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
                    ? .required(parameter.name, type: type, description: parameter.description)
                    : .optional(parameter.name, type: type, description: parameter.description)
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

/// Splits a model's raw streamed text into visible reply text and inline
/// `<think>...</think>` chain-of-thought. Qwen3 (and other reasoning
/// models) write their actual thinking inline in the response text by
/// default — without this, that whole internal monologue showed up
/// verbatim as the "reply," which is what made the model look like it
/// was just dumping raw thoughts instead of answering. Reasoning now
/// routes to a `.thinking` part (a collapsible aside in the UI) via
/// `ProviderEvent.reasoningDelta`, and only the real answer becomes the
/// visible reply.
///
/// Handles a tag split across two stream chunks (e.g. "<th" then "ink>")
/// by holding back a trailing partial marker prefix until more text
/// arrives, the same technique `LlamaProvider`'s tool-call holdback uses.
private struct ThinkTagSplitter {
    private static let open = "<think>"
    private static let close = "</think>"

    private var held = ""
    private var insideThink = false

    mutating func push(_ piece: String) -> [ProviderEvent] {
        held += piece
        var events: [ProviderEvent] = []
        while true {
            let marker = insideThink ? Self.close : Self.open
            if let range = held.range(of: marker) {
                let before = String(held[..<range.lowerBound])
                if !before.isEmpty {
                    events.append(insideThink ? .reasoningDelta(before) : .textDelta(before))
                }
                held = String(held[range.upperBound...])
                insideThink.toggle()
                continue
            }
            let holdFrom = Self.partialMatchStart(in: held, marker: marker)
            let visible = String(held[..<holdFrom])
            held = String(held[holdFrom...])
            if !visible.isEmpty {
                events.append(insideThink ? .reasoningDelta(visible) : .textDelta(visible))
            }
            break
        }
        return events
    }

    /// Whatever's left once the stream ends — mid-tag-looking text that
    /// never completed is just shown as-is rather than dropped.
    mutating func flush() -> [ProviderEvent] {
        defer { held = "" }
        guard !held.isEmpty else { return [] }
        return [insideThink ? .reasoningDelta(held) : .textDelta(held)]
    }

    private static func partialMatchStart(in text: String, marker: String) -> String.Index {
        var index = text.startIndex
        while index < text.endIndex {
            if marker.hasPrefix(String(text[index...])) { return index }
            index = text.index(after: index)
        }
        return text.endIndex
    }
}
