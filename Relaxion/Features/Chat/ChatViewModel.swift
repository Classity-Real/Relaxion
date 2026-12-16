import Combine
import Foundation

@MainActor
final class ChatViewModel: ObservableObject {
    @Published private(set) var messages: [SessionMessage] = []
    @Published private(set) var isLoading = false
    @Published var draft = ""
    @Published var errorMessage: String?

    let session: Session
    private let service: OpenCodeService
    private let eventStream: SessionEventStream

    init(session: Session, connection: ServerConnection) {
        self.session = session
        service = OpenCodeService(connection: connection)
        eventStream = SessionEventStream(connection: connection, sessionID: session.id)
    }

    var isAgentBusy: Bool {
        if case .assistant(let m) = messages.last, m.isStreaming { return true }
        return false
    }

    func onAppear() {
        eventStream.start()
        Task { await load() }
        observeStream()
    }

    func onDisappear() {
        eventStream.stop()
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await service.listMessages(sessionID: session.id)
            messages = page.data
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        // Optimistic append so the bubble appears instantly; the real
        // server-confirmed copy arrives moments later over the event
        // stream and `load()` reconciles it.
        messages.append(.user(.init(id: MessageID(rawValue: "pending-\(UUID().uuidString)"), text: text, time: .init(created: Date().timeIntervalSince1970, updated: Date().timeIntervalSince1970, busy: nil, idle: nil, viewed: nil, archived: nil))))
        do {
            try await service.sendPrompt(sessionID: session.id, text: text)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func interrupt() async {
        do {
            try await service.interrupt(sessionID: session.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var cancellables: Set<AnyCancellable> = []

    private func observeStream() {
        eventStream.$lastSignal
            .compactMap { $0 }
            .sink { [weak self] _ in
                // Any signal is cheap enough to just reconcile the tail
                // from the server rather than patch individual parts —
                // opencode's event payloads are summarized, not full
                // message bodies, so a re-fetch is the source of truth.
                Task { await self?.load() }
            }
            .store(in: &cancellables)
    }
}
