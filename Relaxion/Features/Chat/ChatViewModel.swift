import Combine
import Foundation

@MainActor
final class ChatViewModel: ObservableObject {
    @Published private(set) var session: AgentSession
    @Published var draft = ""
    @Published var errorMessage: String?

    private let environment: AppEnvironment
    private var runTask: Task<Void, Never>?

    init(session: AgentSession, environment: AppEnvironment) {
        self.session = session
        self.environment = environment
    }

    var isBusy: Bool { session.isBusy }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy else { return }
        draft = ""

        session.turns.append(.user(.init(id: UUID(), text: text, createdAt: Date())))
        persist()

        let engine = environment.makeEngine(model: session.model)

        let assistantID = UUID()
        session.turns.append(.assistant(.init(id: assistantID, parts: [], createdAt: Date())))
        persist()

        let historySnapshot = session.turns
        let repo = session.repo

        runTask = Task { [weak self] in
            guard let self else { return }
            var streamedText = ""

            let (parts, error) = await engine.run(
                history: historySnapshot,
                repo: repo,
                onTextDelta: { [weak self] delta in
                    guard let self else { return }
                    streamedText += delta
                    self.updateAssistantTurn(id: assistantID) { turn in
                        turn.parts = Self.mergingTextDelta(into: turn.parts, fullText: streamedText)
                    }
                },
                onToolCall: { [weak self] call in
                    guard let self else { return }
                    // Text after a tool call is a new segment — don't
                    // merge it into the pre-tool text part.
                    streamedText = ""
                    self.updateAssistantTurn(id: assistantID) { turn in
                        turn.parts = Self.upserting(call, into: turn.parts)
                    }
                }
            )

            self.updateAssistantTurn(id: assistantID) { turn in
                // `parts` already reflects every streamed delta and tool
                // call via the callbacks above; `run`'s own `parts`
                // return value is the authoritative final content
                // (it also replays history consistently), so prefer it
                // when non-empty.
                if !parts.isEmpty { turn.parts = parts }
                turn.finishedAt = Date()
                turn.error = error
            }
            self.persist()
        }
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        guard let id = lastAssistantID else { return }
        updateAssistantTurn(id: id) { turn in
            turn.finishedAt = Date()
        }
        persist()
    }

    private var lastAssistantID: UUID? {
        if case .assistant(let t) = session.turns.last { return t.id }
        return nil
    }

    private func updateAssistantTurn(id: UUID, _ mutate: (inout ChatTurn.AssistantTurn) -> Void) {
        guard let index = session.turns.firstIndex(where: { $0.id == id }) else { return }
        guard case .assistant(var turn) = session.turns[index] else { return }
        mutate(&turn)
        session.turns[index] = .assistant(turn)
    }

    private func persist() {
        environment.sessions.update(session)
    }

    /// Keeps a single trailing `.text` part up to date as deltas stream
    /// in, rather than appending a new part per delta.
    private static func mergingTextDelta(into parts: [TurnPart], fullText: String) -> [TurnPart] {
        var parts = parts
        if case .text = parts.last {
            parts[parts.count - 1] = .text(fullText)
        } else {
            parts.append(.text(fullText))
        }
        return parts
    }

    private static func upserting(_ call: TurnPart.ToolCall, into parts: [TurnPart]) -> [TurnPart] {
        var parts = parts
        if let index = parts.firstIndex(where: {
            if case .toolCall(let existing) = $0 { return existing.id == call.id }
            return false
        }) {
            parts[index] = .toolCall(call)
        } else {
            parts.append(.toolCall(call))
        }
        return parts
    }
}
