import Foundation

/// `LLMProvider` backed by llama.cpp (GGUF) — the on-device backend
/// for GPUs where MLX cannot run (pre-A14), and a CPU-friendly
/// alternative everywhere else. Unlike MLX's ChatSession there is no
/// built-in tool dispatch in the bare llama.cpp C API, so this
/// provider runs the round loop itself: tools are described in the
/// system prompt, the model answers with `<tool_call>{...}</tool_call>`
/// blocks, those are parsed, executed through the shared
/// `AgentEngine` executor, and fed back as `tool` messages until the
/// model answers in plain text. Tool markup is held back from the
/// streamed UI text so raw JSON doesn't flash up mid-turn.
struct LlamaProvider: LLMProvider {
    let store: LocalModelStore
    let fileName: String

    func streamTurn(
        systemPrompt: String,
        messages: [ChatMessage],
        tools: [ToolDefinition],
        executeTool: @escaping @Sendable (ToolCallRequest) async -> ToolExecutionResult,
        onEvent: @escaping @Sendable (ProviderEvent) async -> Void
    ) async throws {
        let engine = try await store.llamaEngine(for: fileName)
        let toolSystemPrompt = systemPrompt + Self.toolInstructions(tools)

        var roundMessages: [(role: String, content: String)] = messages.map { message in
            switch message.role {
            case "assistant":
                // Past tool calls replay as the markup the model emitted.
                if let calls = message.tool_calls, !calls.isEmpty {
                    let markup = calls.map {
                        "<tool_call>\($0.function.arguments)</tool_call>"
                    }.joined()
                    let text = message.content ?? ""
                    return (role: "assistant", content: text.isEmpty ? markup : text + "\n" + markup)
                }
                return (role: "assistant", content: message.content ?? "")
            case "tool":
                return (role: "tool", content: message.content ?? "")
            default:
                return (role: message.role, content: message.content ?? "")
            }
        }

        for _ in 0..<ToolRoundLimit.maxRounds {
            if Task.isCancelled { return }

            var holdback = ToolMarkupHoldback()
            let text = try await engine.generate(
                systemPrompt: toolSystemPrompt,
                messages: roundMessages,
                onPiece: { piece in
                    let visible = holdback.push(piece)
                    if !visible.isEmpty {
                        await onEvent(.textDelta(visible))
                    }
                }
            )

            let calls = Self.parseToolCalls(from: text)
            guard !calls.isEmpty else {
                let tail = holdback.flush()
                if !tail.isEmpty {
                    await onEvent(.textDelta(tail))
                }
                return
            }

            // Replay this round exactly as the model produced it, then
            // append each tool result as its own tool message.
            roundMessages.append((role: "assistant", content: text))
            for request in calls {
                await onEvent(.toolCallStarted(request))
                let result = await executeTool(request)
                await onEvent(.toolCallFinished(id: request.id, succeeded: result.succeeded, summary: result.summary))
                roundMessages.append((role: "tool", content: result.summary))
            }
        }
        throw ProviderError.tooManyToolRounds
    }

    // MARK: Prompt text & tool-call parsing

    private static func toolInstructions(_ tools: [ToolDefinition]) -> String {
        guard !tools.isEmpty else { return "" }
        var text = "\n\nYou can call these tools by emitting exactly one block per call:\n"
        text += "<tool_call>{\"name\": \"<tool name>\", \"arguments\": {...}}</tool_call>\n"
        text += "Available tools:\n"
        for tool in tools {
            let params = tool.parameters.map { param in
                "\"\(param.name)\": \(param.type == .integer ? "integer" : "string")\(param.required ? "" : " (optional)") — \(param.description)"
            }.joined(separator: "; ")
            text += "- \(tool.name)({\(params)}): \(tool.description)\n"
        }
        return text
    }

    /// Extracts `<tool_call>...</tool_call>` JSON blocks (the format
    /// Qwen2.5 emits), falling back to a bare JSON object for the
    /// whole reply when it parses as `{name, arguments}`.
    private static func parseToolCalls(from text: String) -> [ToolCallRequest] {
        var requests: [ToolCallRequest] = []
        var remainder = text[...]

        while let open = remainder.range(of: "<tool_call>"),
              let close = remainder.range(
                  of: "</tool_call>",
                  range: open.upperBound..<remainder.endIndex
              ) {
            let jsonText = remainder[open.upperBound..<close.lowerBound]
            if let request = parseToolJSON(String(jsonText)) {
                requests.append(request)
            }
            remainder = remainder[close.upperBound...]
        }

        if requests.isEmpty,
           let request = parseToolJSON(String(text).trimmingCharacters(in: .whitespacesAndNewlines)) {
            requests.append(request)
        }
        return requests
    }

    private static func parseToolJSON(_ jsonText: String) -> ToolCallRequest? {
        guard let data = jsonText.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let name = object["name"] as? String else {
            return nil
        }
        let argumentsJSON: String
        switch object["arguments"] {
        case let dict as [String: Any]:
            if let argsData = try? JSONSerialization.data(withJSONObject: dict),
               let argsText = String(data: argsData, encoding: .utf8) {
                argumentsJSON = argsText
            } else {
                argumentsJSON = "{}"
            }
        case let string as String:
            argumentsJSON = string
        default:
            argumentsJSON = "{}"
        }
        return ToolCallRequest(id: UUID().uuidString, name: name, argumentsJSON: argumentsJSON)
    }
}

/// Withholds a trailing partial `<tool_call>` marker (and everything
/// from a complete marker onward) from streamed UI text, so tool-call
/// markup never flashes into the chat before it's parsed.
private struct ToolMarkupHoldback {
    private static let marker = "<tool_call>"
    private var held = ""

    mutating func push(_ piece: String) -> String {
        held += piece
        if let start = held.range(of: Self.marker) {
            let visible = String(held[..<start.lowerBound])
            held = String(held[start.lowerBound...])
            return visible
        }
        // Hold back a trailing partial prefix of the marker.
        var holdFrom = held.endIndex
        var index = held.startIndex
        while index < held.endIndex {
            if Self.marker.hasPrefix(String(held[index...])) {
                holdFrom = index
                break
            }
            index = held.index(after: index)
        }
        let visible = String(held[..<holdFrom])
        held = String(held[holdFrom...])
        return visible
    }

    mutating func flush() -> String {
        defer { held = "" }
        return held
    }
}
