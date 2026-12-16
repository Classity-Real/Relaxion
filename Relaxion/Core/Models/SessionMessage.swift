import Foundation

/// opencode's `Session.Message.Info` is a tagged union over eleven variants
/// (`AgentSelected`, `ModelSelected`, `LocationSwitched`, `User`,
/// `Synthetic`, `System`, `Skill`, `Shell`, `Assistant`, `Compaction`,
/// `Idle`) discriminated by a `type` string — there is no single `role`
/// field. Relaxion's chat view only needs to render a handful of these in
/// detail (user turns, assistant turns, and a couple of "system note"
/// style events); everything else is kept as `.other` with its raw type
/// name so the UI can still show *something* instead of silently dropping
/// messages opencode adds in the future.
enum SessionMessage: Identifiable, Hashable {
    case user(User)
    case assistant(Assistant)
    case idle(Idle)
    case compaction(reason: String?, summary: String?)
    case other(id: MessageID, type: String, created: Double)

    var id: MessageID {
        switch self {
        case .user(let m): return m.id
        case .assistant(let m): return m.id
        case .idle(let m): return m.id
        case .compaction(let r, _): return MessageID(rawValue: "compaction-\(r ?? "")-\(UUID().uuidString)")
        case .other(let id, _, _): return id
        }
    }

    var createdAt: Double {
        switch self {
        case .user(let m): return m.time.created
        case .assistant(let m): return m.time.created
        case .idle(let m): return m.time.created
        case .compaction: return 0
        case .other(_, _, let created): return created
        }
    }

    struct User: Hashable {
        let id: MessageID
        let text: String
        let time: Session.Time
    }

    struct Assistant: Hashable {
        let id: MessageID
        let agent: String?
        let model: ModelRef?
        let content: [AssistantPart]
        let time: Time
        let finish: Finish?
        let error: StructuredError?

        struct Time: Hashable {
            let created: Double
            let firstToken: Double?
            let streamed: Double?
            let completed: Double?
        }

        enum Finish: String, Hashable {
            case stop, length, toolCalls = "tool-calls", contentFilter = "content-filter", error, unknown
        }

        /// Still streaming if we have no completion timestamp yet.
        var isStreaming: Bool { time.completed == nil }
    }

    struct Idle: Hashable {
        let id: MessageID
        let time: Session.Time
        let outcome: Session.Outcome?
        let error: StructuredError?
    }
}

/// `Session.StructuredError`.
struct StructuredError: Hashable, Codable {
    let type: String?
    let message: String
    let status: Int?
}

// MARK: - Decoding

extension SessionMessage: Decodable {

    private enum RootKeys: String, CodingKey { case type, id, time }
    private enum TimeKeys: String, CodingKey { case created, updated, busy, idle, viewed, archived }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        let type = try root.decode(String.self, forKey: .type)
        let id = (try? root.decode(MessageID.self, forKey: .id)) ?? MessageID(rawValue: UUID().uuidString)

        switch type {
        case "user":
            let c = try decoder.container(keyedBy: UserCodingKeys.self)
            let text = (try? c.decode(String.self, forKey: .text)) ?? ""
            let time = (try? c.decode(Session.Time.self, forKey: .time)) ?? Session.Time(created: 0, updated: 0, busy: nil, idle: nil, viewed: nil, archived: nil)
            self = .user(User(id: id, text: text, time: time))

        case "assistant":
            let c = try decoder.container(keyedBy: AssistantCodingKeys.self)
            let agent = try? c.decode(String.self, forKey: .agent)
            let model = try? c.decode(ModelRef.self, forKey: .model)
            let content = (try? c.decode([AssistantPart].self, forKey: .content)) ?? []
            let time = (try? c.decode(Assistant.Time.self, forKey: .time))
                ?? Assistant.Time(created: 0, firstToken: nil, streamed: nil, completed: nil)
            let finish = (try? c.decode(String.self, forKey: .finish)).flatMap(Assistant.Finish.init(rawValue:))
            let error = try? c.decode(StructuredError.self, forKey: .error)
            self = .assistant(Assistant(id: id, agent: agent, model: model, content: content, time: time, finish: finish, error: error))

        case "idle":
            let c = try decoder.container(keyedBy: IdleCodingKeys.self)
            let time = (try? c.decode(Session.Time.self, forKey: .time)) ?? Session.Time(created: 0, updated: 0, busy: nil, idle: nil, viewed: nil, archived: nil)
            let outcome = (try? c.decode(String.self, forKey: .outcome)).flatMap(Session.Outcome.init(rawValue:))
            let error = try? c.decode(StructuredError.self, forKey: .error)
            self = .idle(Idle(id: id, time: time, outcome: outcome, error: error))

        case "compaction":
            let c = try decoder.container(keyedBy: CompactionCodingKeys.self)
            let reason = try? c.decode(String.self, forKey: .reason)
            let summary = try? c.decode(String.self, forKey: .summary)
            self = .compaction(reason: reason, summary: summary)

        default:
            let created = (try? root.nestedContainer(keyedBy: TimeKeys.self, forKey: .time))
                .flatMap { try? $0.decode(Double.self, forKey: .created) } ?? 0
            self = .other(id: id, type: type, created: created)
        }
    }

    private enum UserCodingKeys: String, CodingKey { case text, time }
    private enum AssistantCodingKeys: String, CodingKey { case agent, model, content, time, finish, error }
    private enum IdleCodingKeys: String, CodingKey { case time, outcome, error }
    private enum CompactionCodingKeys: String, CodingKey { case reason, summary }
}

extension SessionMessage.Assistant.Time: Decodable {
    private enum Keys: String, CodingKey { case created, firstToken, streamed, completed }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        created = (try? c.decode(Double.self, forKey: .created)) ?? 0
        firstToken = try? c.decode(Double.self, forKey: .firstToken)
        streamed = try? c.decode(Double.self, forKey: .streamed)
        completed = try? c.decode(Double.self, forKey: .completed)
    }
}
