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
    /// Thinking mode: before answering, the engine runs a research/
    /// planning pass (read-only tools + web) whose plan is shown as a
    /// collapsible "thinking" block and injected into the main pass.
    var thinkingMode: Bool
    var turns: [ChatTurn]
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), title: String = "New session", repo: RepoRef? = nil, model: String, thinkingMode: Bool = false) {
        self.id = id
        self.title = title
        self.repo = repo
        self.model = model
        self.thinkingMode = thinkingMode
        turns = []
        createdAt = Date()
        updatedAt = Date()
    }

    enum CodingKeys: String, CodingKey {
        case id, title, repo, model, thinkingMode, turns, createdAt, updatedAt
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

/// A file attached to a user message. Images are JPEGs saved under
/// Documents/attachments/ (see `ChatViewModel`); text files are
/// recorded by name only — their contents were inlined into the
/// message text when sent.
struct ChatAttachment: Identifiable, Codable, Hashable {
    enum Kind: String, Codable, Hashable {
        case image
        case textFile
    }

    let id: UUID
    var kind: Kind
    /// Image: saved file name under Documents/attachments/.
    /// Text file: the original file name.
    var fileName: String
}

/// Sessions persisted before attachments existed have user turns
/// without the `attachments` key — decode those as empty rather than
/// failing the whole file.
extension ChatTurn.UserTurn {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        attachments = try container.decodeIfPresent([ChatAttachment].self, forKey: .attachments) ?? []
        createdAt = try container.decode(Date.self, forKey: .createdAt)
    }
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
        /// Attachments sent with this message (photos and text
        /// files). Text-file *contents* are inlined into `text` at
        /// send time; this records what was attached for display
        /// and, for images, which saved file to load.
        var attachments: [ChatAttachment]
        var createdAt: Date

        init(id: UUID, text: String, createdAt: Date, attachments: [ChatAttachment] = []) {
            self.id = id
            self.text = text
            self.createdAt = createdAt
            self.attachments = attachments
        }

        enum CodingKeys: String, CodingKey {
            case id, text, attachments, createdAt
        }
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

/// Custom decode so sessions persisted before thinking mode existed
/// (no `thinkingMode` key) still load, as thinking-off.
extension AgentSession {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        repo = try container.decodeIfPresent(RepoRef.self, forKey: .repo)
        model = try container.decode(String.self, forKey: .model)
        thinkingMode = try container.decodeIfPresent(Bool.self, forKey: .thinkingMode) ?? false
        turns = try container.decode([ChatTurn].self, forKey: .turns)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

/// A piece of an assistant turn — plain text, a thinking-mode plan,
/// or a tool call Relaxion's `AgentEngine` executed on the model's
/// behalf.
enum TurnPart: Identifiable, Codable, Hashable {
    case text(String)
    case thinking(String)
    case toolCall(ToolCall)

    var id: String {
        switch self {
        case .text(let s): return "text-\(s.hashValue)"
        case .thinking(let s): return "thinking-\(s.hashValue)"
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
