import Foundation

// opencode's OpenAPI spec types IDs as opaque, prefixed strings
// (e.g. `msg_...`). We keep them as thin `RawRepresentable` wrappers rather
// than bare `String` so the compiler stops us from passing a session ID
// where a message ID is expected.

struct SessionID: Hashable, Codable, RawRepresentable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

struct MessageID: Hashable, Codable, RawRepresentable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

struct ProjectID: Hashable, Codable, RawRepresentable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// `Model.Ref` — references a provider's model, optionally pinned to a
/// specific variant (e.g. a reasoning-effort tier).
struct ModelRef: Hashable, Codable {
    let id: String
    let providerID: String
    let variant: String?
}
