import Combine
import Foundation

/// Root object shared through the SwiftUI environment. Owns the two
/// credential stores and the local session store — nothing here reaches
/// out to a desktop/PC opencode process; the only network calls Relaxion
/// makes are straight to OpenCode Zen and the GitHub API.
@MainActor
final class AppEnvironment: ObservableObject {
    let credentials: CredentialStore
    let sessions: SessionStore
    private var cancellables: Set<AnyCancellable> = []

    init() {
        credentials = CredentialStore()
        sessions = SessionStore()

        // Forward child ObservableObjects' changes onto this object's own
        // `objectWillChange`, since views only hold
        // `@EnvironmentObject var environment: AppEnvironment`.
        credentials.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        sessions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    /// Always returns an engine — there's no sign-in gate. With no stored
    /// OpenCode credential, this falls back to `OpenCodeZenClient.publicAPIKey`,
    /// the same anonymous "public" credential opencode's own CLI uses for
    /// free models with zero sign-in.
    func makeEngine(model: String) -> AgentEngine {
        let apiKey = credentials.openCode?.apiKey ?? OpenCodeZenClient.publicAPIKey
        return AgentEngine(apiKey: apiKey, githubToken: credentials.gitHub?.token, model: model)
    }
}
