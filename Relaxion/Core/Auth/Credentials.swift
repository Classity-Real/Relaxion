import Combine
import Foundation

/// The two credentials Relaxion needs, both entered once in onboarding and
/// kept in the Keychain — there is no "pair with a PC" step anywhere in
/// this app. Everything runs on-device: the agent loop lives in
/// `AgentEngine`, and these are just the two services it talks to over
/// plain HTTPS.
struct OpenCodeCredential: Codable, Equatable {
    /// A key from the user's free OpenCode account (opencode.ai → sign in
    /// → API keys). Needed because OpenCode Zen's free models — DeepSeek
    /// V4.1 Flash Free, Big Pickle, and friends — are gated behind an
    /// OpenCode account even though they cost nothing and need no
    /// Anthropic/OpenAI key of your own. Sent as `Authorization: Bearer
    /// <key>` to `https://opencode.ai/inference/...`.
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

    /// The app is usable once there's a model to talk to; GitHub is only
    /// needed when the agent actually touches a repo, so it's not
    /// required to reach the session list.
    var isReady: Bool { openCode != nil }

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
