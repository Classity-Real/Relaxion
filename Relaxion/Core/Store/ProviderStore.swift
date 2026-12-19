import Combine
import Foundation

/// A user-added, OpenAI-compatible inference provider (OpenAI,
/// OpenRouter, a local LM Studio/Ollama server on the LAN, …).
/// Stored in the Keychain alongside the other credentials — the
/// API key never lands in UserDefaults or the sessions file.
struct CustomProvider: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    /// Base URL as entered, e.g. "https://api.openai.com/v1".
    var baseURLString: String
    var apiKey: String
    var models: [String]

    var hostLabel: String {
        URL(string: baseURLString)?.host() ?? baseURLString
    }

    /// Session model id for one of this provider's models:
    /// `provider/<uuid>/<model id>` (model ids may contain slashes).
    func sessionModelID(forModel model: String) -> String {
        "provider/\(id.uuidString)/\(model)"
    }
}

@MainActor
final class ProviderStore: ObservableObject {
    @Published private(set) var providers: [CustomProvider] = []

    private let keychain = KeychainStore()
    private let storageKey = "relaxion.custom-providers"

    init() {
        providers = keychain.read([CustomProvider].self, forKey: storageKey) ?? []
    }

    func add(_ provider: CustomProvider) {
        providers.append(provider)
        save()
    }

    func delete(id: UUID) {
        providers.removeAll { $0.id == id }
        save()
    }

    private func save() {
        keychain.write(providers, forKey: storageKey)
    }

    // MARK: Endpoint resolution & model fetching

    /// Resolves a user-entered base URL to a `/chat/completions`
    /// endpoint: trims trailing slashes, accepts an already-complete
    /// endpoint, otherwise appends `/chat/completions`.
    nonisolated static func endpoint(baseURLString: String) -> URL? {
        var base = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.isEmpty { return nil }
        if base.hasSuffix("/chat/completions") {
            return URL(string: base)
        }
        return URL(string: base + "/chat/completions")
    }

    /// `GET <base>/models` (the OpenAI-compatible model list),
    /// returning sorted model ids.
    nonisolated static func fetchModels(baseURLString: String, apiKey: String) async throws -> [String] {
        var base = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/chat/completions") {
            base = String(base.dropLast("/chat/completions".count))
        }
        guard let url = URL(string: base + "/models") else {
            throw ProviderFetchError.badURL
        }
        var request = URLRequest(url: url)
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ProviderFetchError.http(http.statusCode)
        }
        struct ModelsResponse: Decodable { let data: [Model] }
        struct Model: Decodable { let id: String }
        let decoded = try JSONDecoder().decode(ModelsResponse.self, from: data)
        return decoded.data.map(\.id).sorted()
    }
}

enum ProviderFetchError: LocalizedError {
    case badURL
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .badURL:
            return "That base URL doesn't look valid."
        case .http(let status):
            return "The provider returned HTTP \(status) listing models. Check the base URL (include /v1) and API key."
        }
    }
}
