import Foundation

/// Mirrors `Session.Info` from opencode's OpenAPI spec. Only the fields
/// Relaxion's UI actually reads are modeled strictly; everything else opencode
/// might add to this object later is tolerated because we decode with
/// `keyDecodingStrategy` defaults and ignore unknown keys (Swift's
/// `Decodable` already does this — no extra work needed).
struct Session: Identifiable, Hashable, Codable {
    let id: SessionID
    let parentID: SessionID?
    let projectID: ProjectID
    let title: String?
    let agent: String?
    let model: ModelRef?
    let time: Time
    let tokens: TokenUsage
    let cost: Double
    let outcome: Outcome?

    struct Time: Hashable, Codable {
        let created: Double
        let updated: Double
        let busy: Double?
        let idle: Double?
        let viewed: Double?
        let archived: Double?
    }

    enum Outcome: String, Codable, Hashable {
        case succeeded, failed, interrupted
    }

    var isArchived: Bool { time.archived != nil }

    /// `true` while opencode is actively running the agent for this
    /// session — i.e. `time.busy` is newer than `time.idle`.
    var isRunning: Bool {
        guard let busy = time.busy else { return false }
        guard let idle = time.idle else { return true }
        return busy > idle
    }

    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Untitled session" : trimmed
    }
}

/// `TokenUsage.Info`.
struct TokenUsage: Hashable, Codable {
    let input: Int
    let output: Int
    let reasoning: Int?
    let cache: Cache?

    struct Cache: Hashable, Codable {
        let read: Int
        let write: Int
    }

    static let zero = TokenUsage(input: 0, output: 0, reasoning: 0, cache: nil)
}

/// A page of `GET /api/session`. opencode calls this `SessionsResponse` —
/// we keep the generic `Page<T>` name since the shape (an array plus a
/// forward/backward cursor) repeats for messages too. `Decodable`-only
/// because Relaxion never needs to re-encode a page it received (session
/// and message *writes* go through their own small request-body structs
/// in `OpenCodeService`), and `SessionMessage`'s tagged-union decoding
/// means it only conforms to `Decodable`, not `Encodable`.
struct Page<T: Decodable>: Decodable {
    let data: [T]
    let cursor: Cursor?

    struct Cursor: Decodable {
        let next: String?
        let previous: String?
    }
}
