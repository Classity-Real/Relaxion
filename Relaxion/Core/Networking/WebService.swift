import Foundation

/// The agent's eyes on the web: `web_fetch` (read a URL) and
/// `web_search` (DuckDuckGo Instant Answer API — no key needed).
/// Both are read-only, so they're available in thinking mode too.
enum WebService {
    enum WebError: LocalizedError {
        case badURL(String)
        case http(Int)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .badURL(let value):
                return "Not a valid URL: \(value)"
            case .http(let status):
                return "The server returned HTTP \(status)."
            case .unreadable:
                return "Couldn't read any text from that page."
            }
        }
    }

    /// Fetches a URL and returns its visible text, tags stripped and
    /// whitespace collapsed, truncated to roughly 8k characters.
    static func fetchText(urlString: String) async throws -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let _ = url.scheme else {
            throw WebError.badURL(urlString)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Relaxion/0.3 (iOS coding agent)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw WebError.http(http.statusCode)
        }
        let raw = String(decoding: data, as: UTF8.self)
        let text = stripHTML(raw)
        guard !text.isEmpty else { throw WebError.unreadable }
        return String(text.prefix(8000))
    }

    /// DuckDuckGo Instant Answers: abstract + related-topic links.
    static func search(query: String) async throws -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WebError.unreadable }
        guard var components = URLComponents(string: "https://api.duckduckgo.com/") else {
            throw WebError.badURL(query)
        }
        components.queryItems = [
            .init(name: "q", value: trimmed),
            .init(name: "format", value: "json"),
            .init(name: "no_html", value: "1"),
            .init(name: "skip_disambig", value: "1"),
        ]
        guard let url = components.url else { throw WebError.badURL(query) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw WebError.http(http.statusCode)
        }
        struct Answer: Decodable {
            let abstractText: String?
            let abstractURL: String?
            let heading: String?
            let relatedTopics: [Topic]?

            enum CodingKeys: String, CodingKey {
                case abstractText = "AbstractText"
                case abstractURL = "AbstractURL"
                case heading = "Heading"
                case relatedTopics = "RelatedTopics"
            }

            struct Topic: Decodable {
                let text: String?
                let firstURL: String?

                enum CodingKeys: String, CodingKey {
                    case text = "Text"
                    case firstURL = "FirstURL"
                }
            }
        }
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        var lines: [String] = []
        if let heading = answer.heading, !heading.isEmpty {
            lines.append(heading)
        }
        if let abstract = answer.abstractText, !abstract.isEmpty {
            lines.append(abstract)
            if let url = answer.abstractURL { lines.append(url) }
        }
        for topic in (answer.relatedTopics ?? []).prefix(5) {
            if let text = topic.text, !text.isEmpty {
                lines.append("• \(text)")
                if let url = topic.firstURL { lines.append("  \(url)") }
            }
        }
        guard !lines.isEmpty else {
            return "No instant answer for \"\(trimmed)\". Try web_fetch on a specific URL."
        }
        return lines.joined(separator: "\n")
    }

    /// Minimal HTML → text: drop script/style/head, turn tags into
    /// spaces, decode the common entities, collapse whitespace.
    static func stripHTML(_ html: String) -> String {
        var text = html
        for tag in ["script", "style", "head", "noscript"] {
            text = Self.removeBlocks(tag: tag, from: text)
        }
        text = Self.replace(pattern: "<[^>]+>", with: " ", in: text)
        text = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
        while text.contains("  ") {
            text = text.replacingOccurrences(of: "  ", with: " ")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func removeBlocks(tag: String, from text: String) -> String {
        Self.replace(pattern: "<\(tag)\\b[^>]*>.*?</\(tag)>", with: " ", in: text, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    private static func replace(
        pattern: String,
        with replacement: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }
}
