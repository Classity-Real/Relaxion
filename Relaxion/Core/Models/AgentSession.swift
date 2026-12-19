import Foundation

/// A Relaxion session is entirely local — there's no server-side session
/// object to sync with. `SessionStore` persists an array of these as JSON
/// in the app's Documents directory.
struct AgentSession: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var repo: RepoRef?
    /// Which model ids this session's engine runs against. Two shapes:
    ///
    /// - a Zen model id, e.g. `"big-pickle"` — a cloud model served by
    ///   OpenCode Zen (picked from `OpenCodeZenClient.listModels()`).
    /// - `"local/"` + a Hugging Face repo id, e.g.
    ///   `"local/mlx-community/Qwen2.5-Coder-1.5B-Instruct-4bit"` — an
    ///   MLX model running entirely on-device (see `LocalModelStore`).
    ///
    /// The `local/` prefix keeps older persisted sessions (which only
    /// ever stored bare Zen ids) decoding unchanged.
    var model: String
    var turns: [ChatTurn]
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), title: String = "New session", repo: RepoRef? = nil, model: String) {
        self.id = id
        self.title = title
        self.repo = repo
        self.model = model
        turns = []
        createdAt = Date()
        updatedAt = Date()
    }

    var displayTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New session" : title
    }

    /// Prefix marking `model` as an on-device MLX checkpoint rather
    /// than a Zen cloud model id.
    static let localModelPrefix = "local/"

    var isLocalModel: Bool { model.hasPrefix(Self.localModelPrefix) }

    /// Hugging Face repo id when `isLocalModel`, else nil.
    var localHubID: String? {
        guard isLocalModel else { return nil }
        return String(model.dropFirst(Self.localModelPrefix.count))
    }

    /// Prefix marking `model` as a llama.cpp GGUF file (CPU-capable
    /// on-device backend for pre-A14 GPUs), e.g.
    /// `"gguf/qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"`.
    static let ggufModelPrefix = "gguf/"

    var isGGUFModel: Bool { model.hasPrefix(Self.ggufModelPrefix) }

    /// GGUF file name when `isGGUFModel`, else nil.
    var ggufFileName: String? {
        guard isGGUFModel else { return nil }
        return String(model.dropFirst(Self.ggufModelPrefix.count))
    }

    var displayModelName: String {
        if let hubID = localHubID {
            return LocalModelCatalog.models.first { $0.hubID == hubID }?.displayName ?? hubID
        }
        if let fileName = ggufFileName {
            return GGUFModelCatalog.models.first { $0.fileName == fileName }?.displayName ?? fileName
        }
        return model
    }

    /// `true` while the last turn is an assistant turn still being
    /// streamed or still waiting on a tool call.
    var isBusy: Bool {
        if case .assistant(let turn) = turns.last { return !turn.isFinished }
        return false
    }
}

/// A GitHub repository the agent is scoped to for this session — Relaxion
/// doesn't check out a local working copy; every file read/write goes
/// through `GitHubService` against this repo.
struct RepoRef: Codable, Hashable {
    var owner: String
    var name: String
    var branch: String

    var fullName: String { "\(owner)/\(name)" }
}

/// One turn in the conversation. Mirrors the shape opencode itself uses
/// (user turn / assistant turn made of ordered parts), reimplemented
/// locally since Relaxion no longer decodes this from a server.
enum ChatTurn: Identifiable, Codable, Hashable {
    case user(UserTurn)
    case assistant(AssistantTurn)

    var id: UUID {
        switch self {
        case .user(let t): return t.id
        case .assistant(let t): return t.id
        }
    }

    struct UserTurn: Identifiable, Codable, Hashable {
        let id: UUID
        var text: String
        var createdAt: Date
    }

    struct AssistantTurn: Identifiable, Codable, Hashable {
        let id: UUID
        var parts: [TurnPart]
        var createdAt: Date
        /// `nil` while streaming or waiting on a tool result.
        var finishedAt: Date?
        var error: String?

        var isFinished: Bool { finishedAt != nil || error != nil }
    }
}

/// A piece of an assistant turn — plain text, or a tool call Relaxion's
/// `AgentEngine` executed against GitHub on the model's behalf.
enum TurnPart: Identifiable, Codable, Hashable {
    case text(String)
    case toolCall(ToolCall)

    var id: String {
        switch self {
        case .text(let s): return "text-\(s.hashValue)"
        case .toolCall(let c): return "tool-\(c.id)"
        }
    }

    struct ToolCall: Identifiable, Codable, Hashable {
        let id: String
        var name: String
        var argumentsSummary: String
        var status: Status
        var resultSummary: String?

        enum Status: String, Codable, Hashable {
            case running, succeeded, failed
        }
    }
}
