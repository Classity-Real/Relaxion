import Combine
import Foundation

/// Persists `AgentSession`s as a single JSON file in the app's Documents
/// directory. There's no server to sync with — this *is* the source of
/// truth, which is the point of "native, no PC pairing."
@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [AgentSession] = []

    private let fileURL: URL

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = documents.appendingPathComponent("relaxion-sessions.json")
        load()
    }

    func createSession(repo: RepoRef? = nil, model: String, thinkingMode: Bool = false) -> AgentSession {
        let session = AgentSession(repo: repo, model: model, thinkingMode: thinkingMode)
        sessions.insert(session, at: 0)
        save()
        return session
    }

    func rename(_ session: AgentSession, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions[index].title = trimmed
        sessions[index].updatedAt = Date()
        save()
    }

    func delete(_ session: AgentSession) {
        sessions.removeAll { $0.id == session.id }
        save()
    }

    func update(_ session: AgentSession) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        var updated = session
        updated.updatedAt = Date()
        sessions[index] = updated
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        sessions = (try? JSONDecoder().decode([AgentSession].self, from: data)) ?? []
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(sessions) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
