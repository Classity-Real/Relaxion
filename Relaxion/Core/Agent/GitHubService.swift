import Foundation

/// Every "git operation" the agent can perform, implemented against the
/// GitHub REST API rather than a local `git` binary — iOS has no shell
/// and no bundled git, so there's no real working tree to run `git
/// status`/`git commit` against. Instead:
///
/// - reading a file = `GET /repos/{owner}/{repo}/contents/{path}`
/// - writing a file = `PUT /repos/{owner}/{repo}/contents/{path}` (this
///   both stages *and* commits in one call — GitHub's contents API has no
///   separate staging step)
/// - a diff = `GET /repos/{owner}/{repo}/compare/{base}...{head}`
/// - history = `GET /repos/{owner}/{repo}/commits`
/// - branching = `POST /repos/{owner}/{repo}/git/refs`
///
/// This covers real, working git operations end to end (read, edit,
/// commit, branch, diff, log) without ever needing a desktop or a
/// sandboxed shell — just HTTPS.
struct GitHubService: Sendable {
    private let token: String
    private let session: URLSession
    private static let baseURL = URL(string: "https://api.github.com")!

    init(token: String, session: URLSession = .shared) {
        self.token = token
        self.session = session
    }

    private func request(_ path: String, method: String = "GET", query: [URLQueryItem] = []) -> URLRequest {
        var components = URLComponents(url: Self.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    private func send<T: Decodable>(_ req: URLRequest, as type: T.Type) async throws -> T {
        var mutableRequest = req
        if mutableRequest.httpBody != nil, mutableRequest.value(forHTTPHeaderField: "Content-Type") == nil {
            mutableRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: mutableRequest)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if http.statusCode == 401 || http.statusCode == 403 { throw APIError.unauthorized }
            let message = (try? JSONDecoder().decode(GitHubErrorBody.self, from: data))?.message
            throw APIError.server(status: http.statusCode, message: message)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private struct GitHubErrorBody: Decodable { let message: String? }

    // MARK: Repos

    struct Repo: Decodable, Hashable {
        let full_name: String
        let default_branch: String
    }

    func listRepos() async throws -> [Repo] {
        try await send(request("user/repos", query: [.init(name: "sort", value: "updated"), .init(name: "per_page", value: "30")]), as: [Repo].self)
    }

    // MARK: Files

    struct FileContent: Decodable {
        let content: String?
        let encoding: String?
        let sha: String
        let type: String
    }

    func readFile(owner: String, repo: String, path: String, ref: String) async throws -> String {
        let file = try await send(
            request("repos/\(owner)/\(repo)/contents/\(path.urlPathEncoded)", query: [.init(name: "ref", value: ref)]),
            as: FileContent.self
        )
        guard file.type == "file", let base64 = file.content?.replacingOccurrences(of: "\n", with: ""),
              let data = Data(base64Encoded: base64), let text = String(data: data, encoding: .utf8) else {
            throw AgentToolError.unreadableFile(path)
        }
        return text
    }

    private func currentSHA(owner: String, repo: String, path: String, ref: String) async -> String? {
        try? await send(
            request("repos/\(owner)/\(repo)/contents/\(path.urlPathEncoded)", query: [.init(name: "ref", value: ref)]),
            as: FileContent.self
        ).sha
    }

    struct CommitResult: Decodable {
        struct Commit: Decodable { let sha: String; let html_url: String? }
        let commit: Commit
    }

    /// Creates the file if it doesn't exist, or updates it if it does —
    /// GitHub's contents API needs the current blob SHA to update, so this
    /// looks it up first when the caller doesn't already have it.
    @discardableResult
    func writeFile(owner: String, repo: String, path: String, branch: String, content: String, message: String) async throws -> CommitResult {
        let sha = await currentSHA(owner: owner, repo: repo, path: path, ref: branch)
        var req = request("repos/\(owner)/\(repo)/contents/\(path.urlPathEncoded)", method: "PUT")
        let body = WriteBody(
            message: message,
            content: Data(content.utf8).base64EncodedString(),
            branch: branch,
            sha: sha
        )
        req.httpBody = try JSONEncoder().encode(body)
        return try await send(req, as: CommitResult.self)
    }

    private struct WriteBody: Encodable {
        let message: String
        let content: String
        let branch: String
        let sha: String?
    }

    // MARK: Tree / listing

    struct TreeEntry: Decodable, Hashable { let path: String; let type: String }
    private struct TreeResponse: Decodable { let tree: [TreeEntry] }

    func listTree(owner: String, repo: String, ref: String) async throws -> [TreeEntry] {
        try await send(
            request("repos/\(owner)/\(repo)/git/trees/\(ref)", query: [.init(name: "recursive", value: "1")]),
            as: TreeResponse.self
        ).tree
    }

    // MARK: History & diff

    struct Commit: Decodable, Hashable {
        struct Author: Decodable, Hashable { let name: String?; let date: String? }
        struct Info: Decodable, Hashable { let message: String; let author: Author? }
        let sha: String
        let commit: Info
        let html_url: String?
    }

    func listCommits(owner: String, repo: String, branch: String, limit: Int = 20) async throws -> [Commit] {
        try await send(
            request("repos/\(owner)/\(repo)/commits", query: [.init(name: "sha", value: branch), .init(name: "per_page", value: "\(limit)")]),
            as: [Commit].self
        )
    }

    struct Comparison: Decodable {
        struct FileDiff: Decodable, Hashable {
            let filename: String
            let status: String
            let additions: Int
            let deletions: Int
            let patch: String?
        }
        let files: [FileDiff]?
        let ahead_by: Int
        let behind_by: Int
    }

    func diff(owner: String, repo: String, base: String, head: String) async throws -> Comparison {
        try await send(request("repos/\(owner)/\(repo)/compare/\(base)...\(head)"), as: Comparison.self)
    }

    // MARK: Branches

    struct Ref: Decodable { struct Object: Decodable { let sha: String }; let object: Object }

    func createBranch(owner: String, repo: String, newBranch: String, fromRef: String) async throws {
        let base = try await send(request("repos/\(owner)/\(repo)/git/ref/heads/\(fromRef)"), as: Ref.self)
        var req = request("repos/\(owner)/\(repo)/git/refs", method: "POST")
        struct Body: Encodable { let ref: String; let sha: String }
        req.httpBody = try JSONEncoder().encode(Body(ref: "refs/heads/\(newBranch)", sha: base.object.sha))
        _ = try await send(req, as: Ref.self)
    }
}

private extension String {
    var urlPathEncoded: String {
        split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
    }
}

enum AgentToolError: LocalizedError {
    case unreadableFile(String)
    case missingRepo
    case unknownTool(String)
    case badArguments(String)

    var errorDescription: String? {
        switch self {
        case .unreadableFile(let path): return "Couldn't read \(path) as text."
        case .missingRepo: return "This session isn't attached to a repository yet."
        case .unknownTool(let name): return "Unknown tool: \(name)"
        case .badArguments(let detail): return "Bad tool arguments: \(detail)"
        }
    }
}
