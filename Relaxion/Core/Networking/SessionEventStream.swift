import Combine
import Foundation

/// Drives `GET /api/experimental/session/{id}/log?after=<cursor>&follow=true`
/// and republishes each decoded `SessionLogItem` as a typed signal the chat
/// screen can react to, reconnecting with an updated `after` cursor on
/// drop so a flaky connection resumes instead of losing events — this is
/// the durable per-session log, not the volatile global `/api/event` bus
/// (see `SSEClient`'s doc comment for the distinction).
@MainActor
final class SessionEventStream: ObservableObject {
    enum Signal {
        /// A message was created or updated — reload it from
        /// `GET /api/session/{id}/message/{messageID}` (or just re-list;
        /// Relaxion keeps this simple and re-fetches the tail on any
        /// signal rather than patching individual parts in place).
        case messageChanged(MessageID?)
        case sessionIdle
        case reconnecting
    }

    @Published private(set) var lastSignal: Signal?
    @Published private(set) var isConnected = false

    private let connection: ServerConnection
    private let sessionID: SessionID
    private var runLoop: Task<Void, Never>?
    private var cursor: String?

    init(connection: ServerConnection, sessionID: SessionID) {
        self.connection = connection
        self.sessionID = sessionID
    }

    func start() {
        guard runLoop == nil else { return }
        runLoop = Task { [weak self] in
            await self?.runForever()
        }
    }

    func stop() {
        runLoop?.cancel()
        runLoop = nil
        isConnected = false
    }

    private func runForever() async {
        let client = APIClient(connection: connection)
        var backoff: UInt64 = 1

        while !Task.isCancelled {
            var query: [URLQueryItem] = [.init(name: "follow", value: "true")]
            if let cursor { query.append(.init(name: "after", value: cursor)) }
            let request = await client.sseRequest(
                baseURL: connection.baseURL,
                path: "api/experimental/session/\(sessionID.rawValue)/log",
                token: connection.token,
                query: query
            )

            do {
                isConnected = true
                backoff = 1
                let sse = SSEClient()
                try await sse.connect(request) { [weak self] event in
                    Task { @MainActor in self?.handle(event) }
                }
            } catch {
                isConnected = false
                lastSignal = .reconnecting
            }

            guard !Task.isCancelled else { break }
            try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
            backoff = min(backoff * 2, 30)
        }
    }

    private func handle(_ event: SSEEvent) {
        if let id = event.id { cursor = id }

        // SessionLogItem payloads are JSON objects whose own `type` field
        // tells us what changed. Relaxion doesn't need to fully model the
        // 75+ possible names — it only needs to know "a message in this
        // session moved" (anything under session.text/reasoning/tool/step/
        // execution) versus "the agent went idle" versus everything else,
        // which it ignores.
        guard let data = event.data.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return }

        if type.hasPrefix("session.execution.") && type.hasSuffix("ended") {
            lastSignal = .sessionIdle
        } else if type.hasPrefix("session.text.") || type.hasPrefix("session.reasoning.")
            || type.hasPrefix("session.tool.") || type.hasPrefix("session.step.") {
            let messageID = (object["messageID"] as? String).map(MessageID.init(rawValue:))
            lastSignal = .messageChanged(messageID)
        }
    }

    deinit {
        runLoop?.cancel()
    }
}
