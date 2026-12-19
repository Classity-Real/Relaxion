import Foundation

/// The one seam between `AgentEngine` (which owns the system prompt, the
/// persisted history, and tool *execution* against GitHub) and whichever
/// inference backend is actually generating tokens.
///
/// Two backends conform:
///
/// - `ZenProvider` — the existing OpenCode Zen HTTP streaming client.
///   This is a cloud model: it needs network and (for paid models) a key.
/// - `LocalMLXProvider` — a real LLM running *on the phone* via MLX
///   (`ml-explore/mlx-swift-lm`): open weights are downloaded once from
///   Hugging Face, cached on device, and every token after that is
///   generated locally with no server and no API key involved.
///
/// A provider runs one full assistant turn — including any internal
/// tool-call rounds its backend performs — streaming `ProviderEvent`s
/// back as they happen, and asking the caller to execute tools through
/// `executeTool` so both backends share the exact same GitHub tools.
protocol LLMProvider: Sendable {
    func streamTurn(
        systemPrompt: String,
        /// Conversation history, oldest first, *excluding* the system
        /// prompt (passed separately). The last message is normally the
        /// user's new prompt; `tool` messages carry earlier tool results
        /// when history is replayed.
        messages: [ChatMessage],
        tools: [ToolDefinition],
        executeTool: @escaping @Sendable (ToolCallRequest) async -> ToolExecutionResult,
        onEvent: @escaping @Sendable (ProviderEvent) async -> Void
    ) async throws
}

/// Canonical chat message shared by every provider. This is the
/// OpenAI-compatible shape `OpenCodeZenClient` already defined (and the
/// shape `AgentEngine` builds from persisted turns); the MLX provider
/// converts it to `Chat.Message`s for its chat templates.
typealias ChatMessage = ZenChatMessage

/// Provider-neutral tool definition — what the model is told it may call.
struct ToolDefinition: Sendable, Hashable {
    enum ParameterType: Sendable, Hashable {
        case string, integer
    }

    struct Parameter: Sendable, Hashable {
        let name: String
        let type: ParameterType
        let description: String
        let required: Bool
    }

    let name: String
    let description: String
    let parameters: [Parameter]
}

/// One tool invocation requested by a model, normalized across backends.
struct ToolCallRequest: Sendable, Hashable {
    let id: String
    let name: String
    /// Arguments as a JSON object string, e.g. `{"path":"README.md"}`.
    let argumentsJSON: String
}

struct ToolExecutionResult: Sendable, Equatable {
    let succeeded: Bool
    /// Text fed back to the model (and shown in the UI) after the call.
    let summary: String
}

enum ProviderEvent: Sendable {
    case textDelta(String)
    /// A model's own inline chain-of-thought (e.g. Qwen3's `<think>...</think>`
    /// preamble before its real answer) — kept separate from `textDelta` so
    /// it renders as a distinct, collapsible "thinking" block instead of
    /// appearing as part of the reply itself.
    case reasoningDelta(String)
    case toolCallStarted(ToolCallRequest)
    case toolCallFinished(id: String, succeeded: Bool, summary: String)
}

enum ProviderError: LocalizedError {
    /// A backend kept asking for tools past the round limit — the same
    /// runaway-loop guard the Zen loop has always had, now enforced for
    /// every backend.
    case tooManyToolRounds

    var errorDescription: String? {
        switch self {
        case .tooManyToolRounds:
            return "Stopped after too many tool-call rounds."
        }
    }
}

/// Hard cap on tool-call rounds inside a single assistant turn, shared
/// by all providers so a small on-device model can't loop forever.
enum ToolRoundLimit {
    static let maxRounds = 8
}

/// Thread-safe counter used inside `@Sendable` tool-dispatch closures
/// (MLX's `toolDispatch` runs off the main actor).
actor ToolRoundGuard {
    private var count = 0

    func next() throws {
        count += 1
        if count > ToolRoundLimit.maxRounds {
            throw ProviderError.tooManyToolRounds
        }
    }
}
