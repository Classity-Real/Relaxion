import Foundation

/// Typed wrapper around `APIClient` for the specific opencode routes
/// Relaxion's UI calls. Keeping this separate from `APIClient` means the
/// low-level HTTP plumbing (auth header, error mapping) stays reusable if
/// Relaxion ever needs a route this file hasn't modeled yet — callers can
/// always drop to `APIClient.send` directly.
struct OpenCodeService {
    let client: APIClient

    init(connection: ServerConnection) {
        client = APIClient(connection: connection)
    }

    // MARK: Sessions

    func listSessions(includeArchived: Bool = false) async throws -> [Session] {
        var query: [URLQueryItem] = [.init(name: "order", value: "desc")]
        if includeArchived { query.append(.init(name: "archived", value: "true")) }
        let page = try await client.get("api/session", query: query, as: Page<Session>.self)
        return page.data
    }

    func createSession(title: String? = nil) async throws -> Session {
        try await client.post("api/session", body: CreateSessionBody(title: title), as: Session.self)
    }

    func deleteSession(_ id: SessionID) async throws {
        try await client.delete("api/session/\(id.rawValue)")
    }

    private struct CreateSessionBody: Encodable {
        let title: String?
    }

    // MARK: Messages

    func listMessages(sessionID: SessionID, cursor: String? = nil) async throws -> Page<SessionMessage> {
        var query: [URLQueryItem] = [.init(name: "order", value: "asc"), .init(name: "limit", value: "100")]
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        return try await client.get("api/session/\(sessionID.rawValue)/message", query: query, as: Page<SessionMessage>.self)
    }

    /// `POST /api/session/{id}/prompt` — sends a user turn and returns once
    /// opencode has *queued* it, not once the agent has replied. The
    /// assistant's response streams in separately via the session's event
    /// log (`SessionEventStream`), which is why `ChatViewModel` doesn't
    /// await this call's response body for the reply itself.
    func sendPrompt(sessionID: SessionID, text: String, model: ModelRef? = nil) async throws {
        try await client.post("api/session/\(sessionID.rawValue)/prompt", body: PromptBody(text: text, model: model))
    }

    private struct PromptBody: Encodable {
        let text: String
        let model: ModelRef?
    }

    func interrupt(sessionID: SessionID, resume: Bool = false) async throws {
        try await client.post("api/session/\(sessionID.rawValue)/interrupt?resume=\(resume)")
    }

    // MARK: Models / providers

    func listModels() async throws -> [ModelSummary] {
        let response = try await client.get("api/model", as: ModelListResponse.self)
        return response.data
    }

    private struct ModelListResponse: Decodable {
        let data: [ModelSummary]
    }
}

/// A trimmed `Model.Info` — just enough for a model picker row.
struct ModelSummary: Identifiable, Decodable, Hashable {
    let id: String
    let providerID: String
    let name: String

    var displayID: String { "\(providerID)/\(id)" }
}
