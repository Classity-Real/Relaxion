import Foundation

/// opencode has no single `Part` union type — an assistant message's
/// `content` array holds `Session.Message.Assistant.{Text,Reasoning,Tool}`,
/// each tagged with its own `type`. Modeled here as one Swift enum so chat
/// rendering can switch over it.
enum AssistantPart: Identifiable, Hashable {
    case text(String)
    case reasoning(String)
    case tool(ToolCall)

    var id: String {
        switch self {
        case .text(let s): return "text-\(s.hashValue)"
        case .reasoning(let s): return "reasoning-\(s.hashValue)"
        case .tool(let t): return "tool-\(t.id)"
        }
    }

    struct ToolCall: Identifiable, Hashable {
        let id: String
        let name: String
        let state: ToolState
    }

    /// Discriminated by `status` in the spec: streaming / running /
    /// completed / error.
    enum ToolState: Hashable {
        case streaming(partialInputJSON: String)
        case running(input: [String: AnyCodableValue])
        case completed(input: [String: AnyCodableValue], summary: String?)
        case failed(input: [String: AnyCodableValue], error: StructuredError)

        var isInFlight: Bool {
            switch self {
            case .streaming, .running: return true
            case .completed, .failed: return false
            }
        }
    }
}

extension AssistantPart: Decodable {
    private enum Keys: String, CodingKey { case type, text, id, name, state }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "text":
            self = .text((try? c.decode(String.self, forKey: .text)) ?? "")
        case "reasoning":
            self = .reasoning((try? c.decode(String.self, forKey: .text)) ?? "")
        case "tool":
            let id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
            let name = (try? c.decode(String.self, forKey: .name)) ?? "tool"
            let state = (try? c.decode(AssistantPart.ToolState.self, forKey: .state)) ?? .running(input: [:])
            self = .tool(ToolCall(id: id, name: name, state: state))
        default:
            // Forward-compatible fallback: treat anything unrecognized as
            // empty text rather than failing to decode the whole message.
            self = .text("")
        }
    }
}

extension AssistantPart.ToolState: Decodable {
    private enum Keys: String, CodingKey { case status, input, content, error }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let status = (try? c.decode(String.self, forKey: .status)) ?? "running"
        switch status {
        case "streaming":
            let raw = (try? c.decode(String.self, forKey: .input)) ?? ""
            self = .streaming(partialInputJSON: raw)
        case "completed":
            let input = (try? c.decode([String: AnyCodableValue].self, forKey: .input)) ?? [:]
            let summary = AssistantPart.ToolState.summarize(content: try? c.decode([ToolContent].self, forKey: .content))
            self = .completed(input: input, summary: summary)
        case "error":
            let input = (try? c.decode([String: AnyCodableValue].self, forKey: .input)) ?? [:]
            let error = (try? c.decode(StructuredError.self, forKey: .error)) ?? StructuredError(type: nil, message: "Tool call failed", status: nil)
            self = .failed(input: input, error: error)
        default: // "running"
            let input = (try? c.decode([String: AnyCodableValue].self, forKey: .input)) ?? [:]
            self = .running(input: input)
        }
    }

    private static func summarize(content: [ToolContent]?) -> String? {
        content?.compactMap { $0.text }.first
    }
}

/// `Tool.Content` — we only care about rendering the first text chunk a
/// completed tool call returns (e.g. a shell command's stdout tail); richer
/// content types (images, structured data) are left for a later pass.
struct ToolContent: Decodable {
    let text: String?
    init(from decoder: Decoder) throws {
        if let c = try? decoder.container(keyedBy: CodingKeys.self) {
            text = try? c.decode(String.self, forKey: .text)
        } else {
            text = nil
        }
    }
    private enum CodingKeys: String, CodingKey { case text }
}

/// Minimal `Any`-ish JSON value so tool `input`/`metadata` objects (whose
/// shape depends on the tool and isn't worth modeling per-tool yet) still
/// decode instead of failing the whole message.
enum AnyCodableValue: Codable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: AnyCodableValue])
    case array([AnyCodableValue])
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let o = try? c.decode([String: AnyCodableValue].self) { self = .object(o) }
        else if let a = try? c.decode([AnyCodableValue].self) { self = .array(a) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }

    /// Convenience for display — e.g. showing a `command` or `filePath`
    /// argument inline under a tool call row.
    var displayString: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return String(n)
        case .bool(let b): return String(b)
        default: return nil
        }
    }
}
