import Combine
import Foundation

/// The two credentials Relaxion needs, both entered once in onboarding and
/// kept in the Keychain — there is no "pair with a PC" step anywhere in
/// this app. Everything runs on-device: the agent loop lives in
/// `AgentEngine`, and these are just the two services it talks to over
/// plain HTTPS.
struct OpenCodeCredential: Codable, Equatable {
    /// A key from a free OpenCode account (opencode.ai → sign in → API
    /// keys). This is entirely optional: opencode's own CLI uses free
    /// Zen models (DeepSeek V4.1 Flash Free, Big Pickle, etc.) with no
    /// sign-in at all, via a hardcoded anonymous credential — see
    /// `OpenCodeZenClient.publicAPIKey`. Signing in here only matters if
    /// the user wants paid/non-free models. Sent as `Authorization:
    /// Bearer <key>` to `https://opencode.ai/inference/...`.
    var apiKey: String
}

struct GitHubCredential: Codable, Equatable {
    /// A personal access token (classic, `repo` scope, or fine-grained
    /// with contents+metadata read/write) — the simplest reliable way for
    /// a hand-built native client to authenticate to the GitHub API
    /// without registering an OAuth app. Used for every "git operation"
    /// the agent performs (`GitHubService`): reading files, committing
    /// changes, branching, diffing, reading history.
    var token: String
    var username: String
}

@MainActor
final class CredentialStore: ObservableObject {
    @Published private(set) var openCode: OpenCodeCredential?
    @Published private(set) var gitHub: GitHubCredential?

    private let keychain = KeychainStore()
    private let openCodeKey = "relaxion.opencode-credential"
    private let gitHubKey = "relaxion.github-credential"

    /// Relaxion is always usable: opencode's own CLI calls OpenCode Zen's
    /// free models with zero sign-in, using a hardcoded anonymous
    /// credential (see `OpenCodeZenClient.publicAPIKey`). Signing in here
    /// is an optional upgrade for paid models, never a gate — so this is
    /// always true, and only kept as a named property so call sites read
    /// clearly.
    var isReady: Bool { true }

    init() {
        openCode = keychain.read(OpenCodeCredential.self, forKey: openCodeKey)
        gitHub = keychain.read(GitHubCredential.self, forKey: gitHubKey)
    }

    func saveOpenCode(_ credential: OpenCodeCredential) {
        openCode = credential
        keychain.write(credential, forKey: openCodeKey)
    }

    func saveGitHub(_ credential: GitHubCredential) {
        gitHub = credential
        keychain.write(credential, forKey: gitHubKey)
    }

    func signOutOpenCode() {
        openCode = nil
        keychain.delete(forKey: openCodeKey)
    }

    func signOutGitHub() {
        gitHub = nil
        keychain.delete(forKey: gitHubKey)
    }
}
