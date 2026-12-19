import Combine
import Foundation

/// Root object shared through the SwiftUI environment. Owns the two
/// credential stores, the local session store, and the on-device
/// model store — nothing here reaches out to a desktop/PC opencode
/// process. Network calls are limited to OpenCode Zen (cloud models),
/// the GitHub API (tools), and one-time Hugging Face model downloads.
@MainActor
final class AppEnvironment: ObservableObject {
    let credentials: CredentialStore
    let sessions: SessionStore
    /// User-added OpenAI-compatible providers (Settings → Providers).
    let providers: ProviderStore
    /// On-device MLX models (download once, run locally forever).
    let localModels = LocalModelStore()
    private var cancellables: Set<AnyCancellable> = []

    init() {
        credentials = CredentialStore()
        sessions = SessionStore()
        providers = ProviderStore()

        // Forward child ObservableObjects' changes onto this object's own
        // `objectWillChange`, since views only hold
        // `@EnvironmentObject var environment: AppEnvironment`.
        credentials.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        sessions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        providers.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        localModels.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    /// Builds the engine for a session's model. `local/…` model ids
    /// run on-device via MLX (no key, no network after the first
    /// download); anything else is a Zen cloud model — with no stored
    /// OpenCode credential it falls back to
    /// `OpenCodeZenClient.publicAPIKey`, the same anonymous "public"
    /// credential opencode's own CLI uses for free models.
    func makeEngine(model: String) -> AgentEngine {
        let provider: any LLMProvider
        if model.hasPrefix("provider/"),
           let parsed = Self.parseProviderModelID(model),
           let custom = providers.providers.first(where: { $0.id == parsed.providerID }),
           let endpoint = ProviderStore.endpoint(baseURLString: custom.baseURLString) {
            provider = ZenProvider(apiKey: custom.apiKey, model: parsed.model, endpoint: endpoint)
        } else if model.hasPrefix(AgentSession.ggufModelPrefix) {
            let fileName = String(model.dropFirst(AgentSession.ggufModelPrefix.count))
            provider = LlamaProvider(store: localModels, fileName: fileName)
        } else if model.hasPrefix(AgentSession.localModelPrefix) {
            let hubID = String(model.dropFirst(AgentSession.localModelPrefix.count))
            provider = LocalMLXProvider(store: localModels, hubID: hubID)
        } else {
            let apiKey = credentials.openCode?.apiKey ?? OpenCodeZenClient.publicAPIKey
            provider = ZenProvider(apiKey: apiKey, model: model)
        }
        return AgentEngine(provider: provider, githubToken: credentials.gitHub?.token)
    }

    /// Parses `provider/<uuid>/<model id>`; the model id itself may
    /// contain slashes (e.g. OpenRouter-style ids).
    static func parseProviderModelID(_ model: String) -> (providerID: UUID, model: String)? {
        let rest = model.dropFirst("provider/".count)
        guard let slash = rest.firstIndex(of: "/"),
              let uuid = UUID(uuidString: String(rest[..<slash])) else { return nil }
        return (uuid, String(rest[rest.index(after: slash)...]))
    }
}
