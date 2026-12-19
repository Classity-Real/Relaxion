import Foundation

/// `LLMProvider` backed by OpenCode Zen — the cloud path Relaxion
/// originally shipped with. The streaming/tool-loop logic here is the
/// loop that used to live inline in `AgentEngine.run`, moved behind
/// the provider seam so `LocalMLXProvider` can sit next to it.
struct ZenProvider: LLMProvider {
    let client: OpenCodeZenClient
    let model: String

    /// `endpoint` defaults to OpenCode Zen; custom providers pass
    /// their own OpenAI-compatible `/chat/completions` URL.
    init(apiKey: String, model: String, endpoint: URL = OpenCodeZenClient.zenEndpoint) {
        client = OpenCodeZenClient(apiKey: apiKey, endpoint: endpoint)
        self.model = model
    }

    func streamTurn(
        systemPrompt: String,
        messages: [ChatMessage],
        tools: [ToolDefinition],
        executeTool: @escaping @Sendable (ToolCallRequest) async -> ToolExecutionResult,
        onEvent: @escaping @Sendable (ProviderEvent) async -> Void
    ) async throws {
        var zenMessages: [ZenChatMessage] = [.system(systemPrompt)]
        zenMessages.append(contentsOf: messages)

        let toolSpecs = tools.map(Self.toolSpec(for:))

        var guardCount = 0
        var rateLimitRetriesLeft = 1 // free-tier 429s are usually transient — worth one quiet retry

        while guardCount < ToolRoundLimit.maxRounds { // hard stop against runaway tool-call loops
            guardCount += 1
            // Boxed so the `@Sendable` streaming closure can record
            // that text already reached the UI this round (called
            // strictly serially by `streamOnce`, hence unchecked).
            final class EmittedFlag: @unchecked Sendable { var value = false }
            let emittedTextThisRound = EmittedFlag()
            do {
                let (text, toolCalls, finishReason) = try await streamOnce(
                    messages: zenMessages,
                    tools: toolSpecs,
                    onTextDelta: { delta in
                        emittedTextThisRound.value = true
                        await onEvent(.textDelta(delta))
                    },
                    onReasoningDelta: { delta in
                        emittedTextThisRound.value = true
                        await onEvent(.reasoningDelta(delta))
                    }
                )

                guard !toolCalls.isEmpty, finishReason == "tool_calls" || finishReason == nil else {
                    return
                }

                zenMessages.append(.assistant(text.isEmpty ? nil : text, toolCalls: toolCalls.map {
                    ZenToolCallRef(id: $0.id, function: .init(name: $0.name, arguments: $0.argumentsJSON))
                }))

                for call in toolCalls {
                    let request = ToolCallRequest(id: call.id, name: call.name, argumentsJSON: call.argumentsJSON)
                    await onEvent(.toolCallStarted(request))
                    let result = await executeTool(request)
                    await onEvent(.toolCallFinished(id: call.id, succeeded: result.succeeded, summary: result.summary))
                    zenMessages.append(.toolResult(id: call.id, text: result.summary))
                }
            } catch APIError.server(429, _) where rateLimitRetriesLeft > 0 && !emittedTextThisRound.value {
                // Only retry if nothing was shown yet — retrying after
                // partial text already streamed would duplicate it.
                rateLimitRetriesLeft -= 1
                guardCount -= 1 // this attempt didn't count against the loop
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        throw ProviderError.tooManyToolRounds
    }

    // MARK: One streamed model round

    private struct AccumulatedToolCall {
        var id: String = ""
        var name: String = ""
        var argumentsJSON: String = ""
    }

    private func streamOnce(
        messages: [ZenChatMessage],
        tools: [ZenToolSpec],
        onTextDelta: @escaping @Sendable (String) async -> Void,
        onReasoningDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> (text: String, toolCalls: [AccumulatedToolCall], finishReason: String?) {
        var text = ""
        var toolCallsByIndex: [Int: AccumulatedToolCall] = [:]
        var finishReason: String?

        for try await event in client.streamChatCompletion(model: model, messages: messages, tools: tools) {
            switch event {
            case .textDelta(let delta):
                text += delta
                await onTextDelta(delta)
            case .reasoningDelta(let delta):
                await onReasoningDelta(delta)
            case .toolCallDelta(let index, let id, let name, let argumentsDelta):
                var call = toolCallsByIndex[index] ?? AccumulatedToolCall()
                if let id { call.id = id }
                if let name { call.name += name }
                if let argumentsDelta { call.argumentsJSON += argumentsDelta }
                toolCallsByIndex[index] = call
            case .finished(let reason):
                finishReason = reason
            }
        }

        let ordered = toolCallsByIndex.keys.sorted().compactMap { toolCallsByIndex[$0] }
        return (text, ordered, finishReason)
    }

    private static func toolSpec(for tool: ToolDefinition) -> ZenToolSpec {
        ZenToolSpec(function: .init(
            name: tool.name,
            description: tool.description,
            parameters: JSONSchema(
                properties: Dictionary(uniqueKeysWithValues: tool.parameters.map { param in
                    (param.name, JSONSchema.Property(
                        type: param.type == .integer ? "integer" : "string",
                        description: param.description
                    ))
                }),
                required: tool.parameters.filter(\.required).map(\.name)
            )
        ))
    }
}
