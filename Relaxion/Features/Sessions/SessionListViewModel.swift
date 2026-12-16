import Combine
import Foundation

@MainActor
final class SessionListViewModel: ObservableObject {
    @Published private(set) var sessions: [Session] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?

    private var service: OpenCodeService

    init(service: OpenCodeService) {
        self.service = service
    }

    func rebind(service: OpenCodeService) {
        self.service = service
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            sessions = try await service.listSessions()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func createSession() async -> Session? {
        do {
            let created = try await service.createSession()
            sessions.insert(created, at: 0)
            return created
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func delete(_ session: Session) async {
        sessions.removeAll { $0.id == session.id }
        do {
            try await service.deleteSession(session.id)
        } catch {
            errorMessage = error.localizedDescription
            await load() // undo the optimistic removal if the server disagreed
        }
    }
}
