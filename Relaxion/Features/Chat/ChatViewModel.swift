import Combine
import Foundation
import UIKit

@MainActor
final class ChatViewModel: ObservableObject {
    @Published private(set) var session: AgentSession
    @Published var draft = ""
    @Published var errorMessage: String?
    /// Attachments queued in the composer, not yet sent.
    @Published private(set) var pendingAttachments: [PendingAttachment] = []

    private let environment: AppEnvironment
    private var runTask: Task<Void, Never>?

    init(session: AgentSession, environment: AppEnvironment) {
        self.session = session
        self.environment = environment
    }

    var isBusy: Bool { session.isBusy }

    var canSend: Bool {
        !isBusy && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty)
    }

    // MARK: Attachments

    enum PendingAttachment: Identifiable {
        case image(id: UUID, fileName: String, thumbnail: UIImage)
        case textFile(id: UUID, name: String, content: String)

        var id: UUID {
            switch self {
            case .image(let id, _, _): return id
            case .textFile(let id, _, _): return id
            }
        }
    }

    /// Downscales, JPEG-encodes, and saves a picked photo for
    /// persistence, then queues it in the composer.
    func addImageAttachment(_ image: UIImage) {
        let scaled = image.scaledToMaxDimension(1024)
        guard let data = scaled.jpegData(compressionQuality: 0.7) else { return }
        let fileName = UUID().uuidString + ".jpg"
        let directory = AgentEngine.attachmentsDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? data.write(to: directory.appendingPathComponent(fileName))) != nil else { return }
        pendingAttachments.append(.image(id: UUID(), fileName: fileName, thumbnail: scaled))
    }

    /// Queues a text file; its contents (truncated) are inlined into
    /// the outgoing message at send time, so every backend — cloud
    /// or on-device — can read it.
    func addTextFile(name: String, content: String) {
        let truncated = String(content.prefix(8000))
        pendingAttachments.append(.textFile(id: UUID(), name: name, content: truncated))
    }

    func removePendingAttachment(id: UUID) {
        pendingAttachments.removeAll { $0.id == id }
    }

    // MARK: Send / stop

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pendingAttachments.isEmpty, !isBusy else { return }

        // On-device text models can't see images — fail loudly here
        // instead of silently dropping them from the message.
        let hasImages = pendingAttachments.contains {
            if case .image = $0 { return true }
            return false
        }
        if hasImages, session.isLocalModel || session.isGGUFModel {
            errorMessage = "This on-device model can't see images. Attachments are kept — switch to an OpenCode Zen cloud model to send photos (text files work everywhere)."
            return
        }

        var fullText = text
        var descriptors: [ChatAttachment] = []
        for attachment in pendingAttachments {
            switch attachment {
            case .image(let id, let fileName, _):
                descriptors.append(ChatAttachment(id: id, kind: .image, fileName: fileName))
            case .textFile(let id, let name, let content):
                descriptors.append(ChatAttachment(id: id, kind: .textFile, fileName: name))
                fullText += "\n\n--- Attached file: \(name) ---\n\(content)"
            }
        }
        draft = ""
        pendingAttachments = []

        session.turns.append(.user(.init(id: UUID(), text: fullText, createdAt: Date(), attachments: descriptors)))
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
            var streamedThinking = ""

            let (parts, error) = await engine.run(
                history: historySnapshot,
                repo: repo,
                thinkingMode: session.thinkingMode,
                onTextDelta: { [weak self] delta in
                    guard let self else { return }
                    streamedText += delta
                    self.updateAssistantTurn(id: assistantID) { turn in
                        turn.parts = Self.mergingTextDelta(into: turn.parts, fullText: streamedText)
                    }
                },
                onThinkingDelta: { [weak self] delta in
                    guard let self else { return }
                    streamedThinking += delta
                    self.updateAssistantTurn(id: assistantID) { turn in
                        turn.parts = Self.mergingThinkingDelta(into: turn.parts, fullText: streamedThinking)
                    }
                },
                onToolCall: { [weak self] call in
                    guard let self else { return }
                    // Text after a tool call is a new segment — don't
                    // merge it into the pre-tool text part.
                    streamedText = ""
                    streamedThinking = ""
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
            self.maybeAutoTitle()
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

    private static func mergingThinkingDelta(into parts: [TurnPart], fullText: String) -> [TurnPart] {
        var parts = parts
        if case .thinking = parts.last {
            parts[parts.count - 1] = .thinking(fullText)
        } else {
            parts.append(.thinking(fullText))
        }
        return parts
    }

    // MARK: Thinking toggle, rename, auto-title

    func toggleThinking() {
        var updated = session
        updated.thinkingMode.toggle()
        session = updated
        persist()
    }

    func rename(to title: String) {
        environment.sessions.rename(session, title: title)
        if let stored = environment.sessions.sessions.first(where: { $0.id == session.id }) {
            session = stored
        }
    }

    /// After the first reply in a still-untitled session, let the
    /// model name it (heuristic fallback). Fire-and-forget.
    private func maybeAutoTitle() {
        guard session.title.trimmingCharacters(in: .whitespacesAndNewlines) == "New session",
              let firstUser = session.turns.first(where: {
                  if case .user = $0 { return true }
                  return false
              }),
              case .user(let userTurn) = firstUser else { return }

        let engine = environment.makeEngine(model: session.model)
        let firstText = userTurn.text
        Task { [weak self] in
            guard let self else { return }
            let suggested = await engine.suggestTitle(firstUserMessage: firstText)
            let title = suggested ?? Self.heuristicTitle(from: firstText)
            guard let title, !title.isEmpty else { return }
            // Don't clobber a name the user set in the meantime.
            guard session.title.trimmingCharacters(in: .whitespacesAndNewlines) == "New session" else { return }
            rename(to: title)
        }
    }

    private static func heuristicTitle(from text: String) -> String? {
        var words = text.split(separator: " ").prefix(7).joined(separator: " ")
        guard !words.isEmpty else { return nil }
        if words.count > 48 {
            words = String(words.prefix(48)).trimmingCharacters(in: .whitespaces)
        }
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

private extension UIImage {
    /// Returns a copy scaled so its longest side is at most `maxDimension` points (pixels here).
    func scaledToMaxDimension(_ maxDimension: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxDimension else { return self }
        let scale = maxDimension / longest
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: newSize)
        return renderer.image { _ in draw(in: CGRect(origin: .zero, size: newSize)) }
    }
}
