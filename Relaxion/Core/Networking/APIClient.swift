import Foundation

enum APIError: LocalizedError {
    case unauthorized
    case server(status: Int, message: String?)
    case decoding(Error)
    case transport(Error)
    case noConnection

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "This server rejected the stored pairing token. Pair again from Settings."
        case .server(let status, let message): return message ?? "The server returned an error (\(status))."
        case .decoding: return "Couldn't understand the server's response."
        case .transport(let error): return error.localizedDescription
        case .noConnection: return "Not connected to an opencode server."
        }
    }
}

/// Talks to the opencode HTTP API described at opencode.ai/docs/openapi.json.
///
/// Auth: the pairing flow (`POST /api/pair` + `GET /auth/connect/{code}`,
/// see `PairingService`) returns a session `token`, documented as "a
/// session token to use as the password". opencode's own spec text doesn't
/// name the exact scheme, so this sends it as HTTP Basic auth with an
/// empty username, which is the standard way to use a bare password-style
/// token. If a real server turns out to expect a bearer header instead,
/// change `authorizationHeaderValue` below — every call site already
/// routes through `request(_:)`, so it's a one-line fix.
actor APIClient {
    private let connection: ServerConnection
    private let session: URLSession

    init(connection: ServerConnection, session: URLSession = .shared) {
        self.connection = connection
        self.session = session
    }

    private var authorizationHeaderValue: String {
        let raw = ":\(connection.token)".data(using: .utf8) ?? Data()
        return "Basic \(raw.base64EncodedString())"
    }

    private func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: connection.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        return components.url!
    }

    private func makeRequest(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: url(path, query: query))
        request.httpMethod = method
        request.setValue(authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    @discardableResult
    func send(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        let request = makeRequest(path, method: method, query: query, body: body)
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return data }
            switch http.statusCode {
            case 200..<300:
                return data
            case 401, 403:
                throw APIError.unauthorized
            default:
                let message = String(data: data, encoding: .utf8)
                throw APIError.server(status: http.statusCode, message: message)
            }
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.transport(error)
        }
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as type: T.Type) async throws -> T {
        let data = try await send(path, query: query)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.decoding(error)
        }
    }

    func post<T: Decodable>(_ path: String, body: Encodable? = nil, as type: T.Type) async throws -> T {
        let data = try body.map { try JSONEncoder().encode(AnyEncodable($0)) }
        let result = try await send(path, method: "POST", body: data)
        do {
            return try JSONDecoder().decode(T.self, from: result)
        } catch {
            throw APIError.decoding(error)
        }
    }

    @discardableResult
    func post(_ path: String, body: Encodable? = nil) async throws -> Data {
        let data = try body.map { try JSONEncoder().encode(AnyEncodable($0)) }
        return try await send(path, method: "POST", body: data)
    }

    func delete(_ path: String) async throws {
        _ = try await send(path, method: "DELETE")
    }

    /// Builds an authenticated `URLRequest` for the SSE endpoints, which
    /// `SSEClient` drives directly with `URLSession.bytes(for:)` since
    /// `send(_:)` is for ordinary request/response calls.
    nonisolated func sseRequest(baseURL: URL, path: String, token: String, query: [URLQueryItem]) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.isEmpty ? nil : query
        var request = URLRequest(url: components.url!)
        let raw = ":\(token)".data(using: .utf8) ?? Data()
        request.setValue("Basic \(raw.base64EncodedString())", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }
}

/// `Encodable` erasure so `post(_:body:)` can take any Codable request body
/// without every call site writing `AnyEncodable(...)` by hand at the
/// `JSONEncoder.encode` call (Swift doesn't let `Encodable` be used as a
/// plain existential with `encode(to:)` directly in all contexts).
private struct AnyEncodable: Encodable {
    private let encodeFunc: (Encoder) throws -> Void
    init(_ wrapped: Encodable) { encodeFunc = wrapped.encode }
    func encode(to encoder: Encoder) throws { try encodeFunc(encoder) }
}
