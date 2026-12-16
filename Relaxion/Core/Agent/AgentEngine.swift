import Foundation

/// Relaxion's own reimplementation of opencode's tool-calling agent loop —
/// running entirely on-device. There is no opencode process anywhere:
/// this talks straight to OpenCode Zen for inference
/// (`OpenCodeZenClient`) and to GitHub for every file/git operation
/// (`GitHubService`), accumulates streamed text and tool-call deltas, runs
/// the tools, feeds results back, and repeats until the model stops.
@MainActor
final class AgentEngine {
    private let zen: OpenCodeZenClient
    private let github: GitHubService?
    private let model: String

    init(apiKey: String, githubToken: String?, model: String) {
        zen = OpenCodeZenClient(apiKey: apiKey)
        github = githubToken.map { GitHubService(token: $0) }
        self.model = model
    }

    /// Runs one full turn: sends `history` (already including the new
    /// user message) plus the system prompt, streams the reply into
    /// `onTextDelta`/`onToolCall`, executes any tool calls against
    /// `repo`, and loops until the model produces a plain finish. Returns
    /// the finished `ChatTurn.AssistantTurn` parts for the caller to
    /// persist.
    func run(
        history: [ChatTurn],
        repo: RepoRef?,
        onTextDelta: @escaping @MainActor (String) -> Void,
        onToolCall: @escaping @MainActor (TurnPart.ToolCall) -> Void
    ) async -> (parts: [TurnPart], error: String?) {
        var zenMessages: [ZenChatMessage] = [.system(Self.systemPrompt(repo: repo))]
        zenMessages.append(contentsOf: history.flatMap(Self.zenMessages(for:)))

        var parts: [TurnPart] = []
        var guardCount = 0
        var rateLimitRetriesLeft = 1 // free-tier 429s are usually transient — worth one quiet retry

        while guardCount < 8 { // hard stop against runaway tool-call loops
            guardCount += 1
            do {
                let (text, toolCalls, finishReason) = try await streamOnce(messages: zenMessages, onTextDelta: onTextDelta)

                if !text.isEmpty {
                    parts.append(.text(text))
                }

                guard !toolCalls.isEmpty, finishReason == "tool_calls" || finishReason == nil else {
                    return (parts, nil)
                }

                zenMessages.append(.assistant(text.isEmpty ? nil : text, toolCalls: toolCalls.map {
                    ZenToolCallRef(id: $0.id, function: .init(name: $0.name, arguments: $0.argumentsJSON))
                }))

                for call in toolCalls {
                    var turnCall = TurnPart.ToolCall(
                        id: call.id,
                        name: call.name,
                        argumentsSummary: call.argumentsJSON,
                        status: .running,
                        resultSummary: nil
                    )
                    onToolCall(turnCall)

                    let result = await execute(call, repo: repo)
                    turnCall.status = result.succeeded ? .succeeded : .failed
                    turnCall.resultSummary = result.summary
                    parts.append(.toolCall(turnCall))
                    onToolCall(turnCall)

                    zenMessages.append(.toolResult(id: call.id, text: result.summary))
                }
            } catch APIError.server(429, _) where rateLimitRetriesLeft > 0 {
                rateLimitRetriesLeft -= 1
                guardCount -= 1 // this attempt didn't count against the loop
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            } catch {
                return (parts, error.localizedDescription)
            }
        }
        return (parts, "Stopped after too many tool-call rounds.")
    }

    // MARK: Streaming one model turn

    private struct AccumulatedToolCall {
        var id: String = ""
        var name: String = ""
        var argumentsJSON: String = ""
    }

    private func streamOnce(
        messages: [ZenChatMessage],
        onTextDelta: @escaping @MainActor (String) -> Void
    ) async throws -> (text: String, toolCalls: [AccumulatedToolCall], finishReason: String?) {
        var text = ""
        var toolCallsByIndex: [Int: AccumulatedToolCall] = [:]
        var finishReason: String?

        // Consumed sequentially on this (@MainActor) method — no closures
        // crossing actor boundaries, so events apply in exactly the order
        // they arrived over the wire.
        for try await event in zen.streamChatCompletion(model: model, messages: messages, tools: Self.toolSpecs) {
            switch event {
            case .textDelta(let delta):
                text += delta
                onTextDelta(delta)
            case .toolCallDelta(let index, let id, let name, let argumentsDelta):
                var call = toolCallsByIndex[index] ?? AccumulatedToolCall()
                if let id { call.id = id }
                if let name { call.name += name }
                if let argumentsDelta { call.argumentsJSON += argumentsDelta }
                toolCallsByIndex[index] = call
            case .finished(let reason):
                finishReason = reason
            }
        }

        let ordered = toolCallsByIndex.keys.sorted().compactMap { toolCallsByIndex[$0] }
        return (text, ordered, finishReason)
    }

    // MARK: Tool execution

    private struct ToolResult { let succeeded: Bool; let summary: String }

    private func execute(_ call: AccumulatedToolCall, repo: RepoRef?) async -> ToolResult {
        guard let github else {
            return ToolResult(succeeded: false, summary: "No GitHub account connected. Connect one in Settings to let me touch a repository.")
        }
        guard let repo else {
            return ToolResult(succeeded: false, summary: AgentToolError.missingRepo.localizedDescription)
        }
        let arguments = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]

        do {
            switch call.name {
            case "git_read_file":
                let path = try require(arguments, "path")
                let text = try await github.readFile(owner: repo.owner, repo: repo.name, path: path, ref: repo.branch)
                return ToolResult(succeeded: true, summary: String(text.prefix(4000)))

            case "git_write_file":
                let path = try require(arguments, "path")
                let content = try require(arguments, "content")
                let message = (arguments["message"] as? String) ?? "Relaxion: update \(path)"
                let commit = try await github.writeFile(owner: repo.owner, repo: repo.name, path: path, branch: repo.branch, content: content, message: message)
                return ToolResult(succeeded: true, summary: "Committed \(commit.commit.sha.prefix(7)) to \(repo.branch): \(message)")

            case "git_list_files":
                let entries = try await github.listTree(owner: repo.owner, repo: repo.name, ref: repo.branch)
                let files = entries.filter { $0.type == "blob" }.map(\.path)
                return ToolResult(succeeded: true, summary: files.prefix(200).joined(separator: "\n"))

            case "git_log":
                let limit = (arguments["limit"] as? Int) ?? 10
                let commits = try await github.listCommits(owner: repo.owner, repo: repo.name, branch: repo.branch, limit: limit)
                let lines = commits.map { "\($0.sha.prefix(7)) \($0.commit.message.split(separator: "\n").first ?? "")" }
                return ToolResult(succeeded: true, summary: lines.joined(separator: "\n"))

            case "git_diff":
                let base = try require(arguments, "base")
                let head = try require(arguments, "head")
                let comparison = try await github.diff(owner: repo.owner, repo: repo.name, base: base, head: head)
                let summary = (comparison.files ?? []).map { "\($0.status) \($0.filename) (+\($0.additions)/-\($0.deletions))" }
                return ToolResult(succeeded: true, summary: summary.joined(separator: "\n"))

            case "git_create_branch":
                let name = try require(arguments, "name")
                let from = (arguments["from"] as? String) ?? repo.branch
                try await github.createBranch(owner: repo.owner, repo: repo.name, newBranch: name, fromRef: from)
                return ToolResult(succeeded: true, summary: "Created branch \(name) from \(from).")

            default:
                throw AgentToolError.unknownTool(call.name)
            }
        } catch {
            return ToolResult(succeeded: false, summary: error.localizedDescription)
        }
    }

    private func require(_ arguments: [String: Any], _ key: String) throws -> String {
        guard let value = arguments[key] as? String else { throw AgentToolError.badArguments(key) }
        return value
    }

    // MARK: Prompt & tool specs

    private static func systemPrompt(repo: RepoRef?) -> String {
        var prompt = """
        You are Relaxion, a coding agent running natively on the user's iPhone. \
        You have no shell and no local filesystem — every file read, file edit, \
        and git operation you perform goes through the GitHub API via your tools. \
        Be concise. When you change a file, write a clear, conventional commit message.
        """
        if let repo {
            prompt += "\n\nYou are working in \(repo.fullName) on branch \(repo.branch)."
        } else {
            prompt += "\n\nNo repository is attached to this session yet, so file/git tools will fail until one is."
        }
        return prompt
    }

    private static func zenMessages(for turn: ChatTurn) -> [ZenChatMessage] {
        switch turn {
        case .user(let t):
            return [.user(t.text)]
        case .assistant(let t):
            // Replaying history: collapse text parts into one assistant
            // message and replay each completed tool call + its result as
            // the call/response pair the API expects.
            let text = t.parts.compactMap { part -> String? in
                if case .text(let s) = part { return s }
                return nil
            }.joined()

            var messages: [ZenChatMessage] = []
            let calls = t.parts.compactMap { part -> TurnPart.ToolCall? in
                if case .toolCall(let c) = part { return c }
                return nil
            }
            if !text.isEmpty || !calls.isEmpty {
                messages.append(.assistant(text.isEmpty ? nil : text, toolCalls: calls.isEmpty ? nil : calls.map {
                    ZenToolCallRef(id: $0.id, function: .init(name: $0.name, arguments: $0.argumentsSummary))
                }))
            }
            for call in calls {
                messages.append(.toolResult(id: call.id, text: call.resultSummary ?? ""))
            }
            return messages
        }
    }

    private static let toolSpecs: [ZenToolSpec] = [
        tool("git_read_file", "Read a text file from the repository at the session's branch.", [
            "path": "Repository-relative file path, e.g. Sources/App.swift"
        ], required: ["path"]),
        tool("git_write_file", "Create or update a file and commit the change.", [
            "path": "Repository-relative file path.",
            "content": "The complete new file contents.",
            "message": "Commit message."
        ], required: ["path", "content"]),
        tool("git_list_files", "List every file path in the repository at the session's branch.", [:], required: []),
        tool("git_log", "List recent commits on the session's branch.", [
            "limit": "Max commits to return (default 10)."
        ], required: []),
        tool("git_diff", "Compare two refs (branches, tags, or commit SHAs) and list changed files.", [
            "base": "Base ref.",
            "head": "Head ref."
        ], required: ["base", "head"]),
        tool("git_create_branch", "Create a new branch.", [
            "name": "New branch name.",
            "from": "Ref to branch from (defaults to the session's branch)."
        ], required: ["name"])
    ]

    private static func tool(_ name: String, _ description: String, _ properties: [String: String], required: [String]) -> ZenToolSpec {
        ZenToolSpec(function: .init(
            name: name,
            description: description,
            parameters: JSONSchema(
                properties: properties.mapValues { JSONSchema.Property(type: "string", description: $0) },
                required: required
            )
        ))
    }
}
