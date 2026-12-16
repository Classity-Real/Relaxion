import Foundation

/// One decoded Server-Sent Event frame.
struct SSEEvent {
    let id: String?
    let event: String?
    let data: String
}

/// A minimal from-scratch SSE line parser over `URLSession.bytes(for:)`.
/// Relaxion's only `text/event-stream` consumer is
/// `OpenCodeZenClient.streamChatCompletion`, which streams an
/// OpenAI-compatible chat completion (`data: {json}` chunks, terminated
/// by `data: [DONE]`) straight from OpenCode Zen — there's no opencode
/// server in the picture, local or remote.
actor SSEClient {
    private var task: Task<Void, Never>?

    /// Starts streaming and calls `onEvent` for each frame until
    /// cancelled or the connection ends.
    func connect(_ request: URLRequest, session: URLSession = .shared, onEvent: @escaping @Sendable (SSEEvent) -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.server(status: http.statusCode, message: nil)
        }

        var id: String?
        var eventName: String?
        var dataLines: [String] = []

        func flush() {
            guard !dataLines.isEmpty else { return }
            onEvent(SSEEvent(id: id, event: eventName, data: dataLines.joined(separator: "\n")))
            id = nil
            eventName = nil
            dataLines = []
        }

        for try await line in bytes.lines {
            if line.isEmpty {
                flush()
                continue
            }
            if line.hasPrefix(":") { continue } // comment / keep-alive
            if let value = line.sansPrefix("id:") { id = value }
            else if let value = line.sansPrefix("event:") { eventName = value }
            else if let value = line.sansPrefix("data:") { dataLines.append(value) }
        }
        flush()
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

private extension String {
    /// SSE fields are `name:` or `name: value` (one optional leading
    /// space after the colon) — this strips the prefix and that one space
    /// if present, per the spec's field-parsing rule.
    func sansPrefix(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        var rest = Substring(dropFirst(prefix.count))
        if rest.first == " " { rest = rest.dropFirst() }
        return String(rest)
    }
}
