import Foundation

/// Relaxion's own reimplementation of opencode's tool-calling agent loop —
/// running entirely on-device. There is no opencode process anywhere:
/// this talks to whichever `LLMProvider` it was given (OpenCode Zen in
/// the cloud, or an MLX model running on the phone itself — see
/// `ModelProvider.swift`) for inference and to GitHub for every
/// file/git operation (`GitHubService`), accumulates streamed text and
/// tool-call events into `TurnPart`s, and executes the tools the model
/// asks for, whichever backend produced them.
@MainActor
final class AgentEngine {
    private let provider: any LLMProvider
    private let github: GitHubService?

    init(provider: any LLMProvider, githubToken: String?) {
        self.provider = provider
        github = githubToken.map { GitHubService(token: $0) }
    }

    /// Runs one full turn: sends `history` (already including the new
    /// user message) plus the system prompt to the provider, streams
    /// the reply into `onTextDelta`/`onToolCall`, executes any tool
    /// calls against `repo` (via the provider's dispatch), and returns
    /// the finished `TurnPart`s for the caller to persist.
    func run(
        history: [ChatTurn],
        repo: RepoRef?,
        thinkingMode: Bool,
        onTextDelta: @escaping @MainActor (String) -> Void,
        onThinkingDelta: @escaping @MainActor (String) -> Void,
        onToolCall: @escaping @MainActor (TurnPart.ToolCall) -> Void
    ) async -> (parts: [TurnPart], error: String?) {
        let messages = history.flatMap(Self.zenMessages(for:))
        let github = self.github

        let executeTool: @Sendable (ToolCallRequest) async -> ToolExecutionResult = { request in
            await Self.execute(request, github: github, repo: repo)
        }

        let builder = TurnPartsBuilder()
        do {
            var mainSystemPrompt = Self.systemPrompt(repo: repo)

            if thinkingMode {
                // Research pass first: read-only tools + web only, plan
                // streamed into a .thinking part, then injected into
                // the main pass as instructions.
                let planExecute: @Sendable (ToolCallRequest) async -> ToolExecutionResult = { request in
                    guard Self.readOnlyToolNames.contains(request.name) else {
                        return ToolExecutionResult(
                            succeeded: false,
                            summary: "Write tools are disabled during thinking mode — research and plan only."
                        )
                    }
                    return await executeTool(request)
                }
                let planTools = Self.toolDefinitions.filter { Self.readOnlyToolNames.contains($0.name) }
                try await provider.streamTurn(
                    systemPrompt: Self.thinkingSystemPrompt(repo: repo),
                    messages: messages,
                    tools: planTools,
                    executeTool: planExecute,
                    onEvent: { event in
                        await builder.applyThinking(event, onThinkingDelta: onThinkingDelta, onToolCall: onToolCall)
                    }
                )
                let plan = builder.thinkingText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !plan.isEmpty {
                    mainSystemPrompt += "\n\nThinking-mode plan produced before this turn — follow it:\n" + plan
                }
            }

            try await provider.streamTurn(
                systemPrompt: mainSystemPrompt,
                messages: messages,
                tools: Self.toolDefinitions,
                executeTool: executeTool,
                onEvent: { event in
                    await builder.apply(event, onTextDelta: onTextDelta, onThinkingDelta: onThinkingDelta, onToolCall: onToolCall)
                }
            )
            return (builder.parts, nil)
        } catch {
            return (builder.parts, error.localizedDescription)
        }
    }

    /// One-word-ish session title from the first user message, asked
    /// of the session's own model (cheap, runs once per session).
    /// Returns nil on any failure — callers fall back to a heuristic.
    func suggestTitle(firstUserMessage: String) async -> String? {
        final class Box: @unchecked Sendable { var text = "" }
        let box = Box()
        let prompt = "Write a short title (at most 6 words, no quotes, no preamble) for a coding session whose first message is:\n\"\(firstUserMessage)\""
        do {
            try await provider.streamTurn(
                systemPrompt: "You name coding sessions. Reply with ONLY the title.",
                messages: [.user(prompt)],
                tools: [],
                executeTool: { _ in ToolExecutionResult(succeeded: false, summary: "") },
                onEvent: { event in
                    if case .textDelta(let delta) = event {
                        box.text += delta
                    }
                }
            )
        } catch {
            return nil
        }
        let cleaned = box.text
            .split(separator: "\n", maxSplits: 1).first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(60))
    }

    /// Tools the thinking (research) pass may use: everything
    /// read-only, nothing that writes.
    private static let readOnlyToolNames: Set<String> = [
        "git_read_file", "git_list_files", "git_log", "git_diff", "web_fetch", "web_search",
    ]

    // MARK: Tool execution (shared by every provider)

    private static func execute(
        _ call: ToolCallRequest,
        github: GitHubService?,
        repo: RepoRef?
    ) async -> ToolExecutionResult {
        func failure(_ summary: String) -> ToolExecutionResult {
            ToolExecutionResult(succeeded: false, summary: summary)
        }
        func success(_ summary: String) -> ToolExecutionResult {
            ToolExecutionResult(succeeded: true, summary: summary)
        }

        let arguments = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]

        // Web tools need neither GitHub nor a repo.
        if call.name == "web_fetch" || call.name == "web_search" {
            do {
                if call.name == "web_fetch" {
                    let url = try require(arguments, "url")
                    return success(try await WebService.fetchText(urlString: url))
                }
                let query = try require(arguments, "query")
                return success(try await WebService.search(query: query))
            } catch {
                return failure(error.localizedDescription)
            }
        }

        guard let github else {
            return failure("No GitHub account connected. Connect one in Settings to let me touch a repository.")
        }
        guard let repo else {
            return failure(AgentToolError.missingRepo.localizedDescription)
        }

        do {
            switch call.name {
            case "git_read_file":
                let path = try require(arguments, "path")
                let text = try await github.readFile(owner: repo.owner, repo: repo.name, path: path, ref: repo.branch)
                return success(String(text.prefix(4000)))

            case "git_write_file":
                let path = try require(arguments, "path")
                let content = try require(arguments, "content")
                let message = (arguments["message"] as? String) ?? "Relaxion: update \(path)"
                let commit = try await github.writeFile(owner: repo.owner, repo: repo.name, path: path, branch: repo.branch, content: content, message: message)
                return success("Committed \(commit.commit.sha.prefix(7)) to \(repo.branch): \(message)")

            case "git_list_files":
                let entries = try await github.listTree(owner: repo.owner, repo: repo.name, ref: repo.branch)
                let files = entries.filter { $0.type == "blob" }.map(\.path)
                return success(files.prefix(200).joined(separator: "\n"))

            case "git_log":
                let limit = (arguments["limit"] as? Int) ?? 10
                let commits = try await github.listCommits(owner: repo.owner, repo: repo.name, branch: repo.branch, limit: limit)
                let lines = commits.map { "\($0.sha.prefix(7)) \($0.commit.message.split(separator: "\n").first ?? "")" }
                return success(lines.joined(separator: "\n"))

            case "git_diff":
                let base = try require(arguments, "base")
                let head = try require(arguments, "head")
                let comparison = try await github.diff(owner: repo.owner, repo: repo.name, base: base, head: head)
                let summary = (comparison.files ?? []).map { "\($0.status) \($0.filename) (+\($0.additions)/-\($0.deletions))" }
                return success(summary.joined(separator: "\n"))

            case "git_create_branch":
                let name = try require(arguments, "name")
                let from = (arguments["from"] as? String) ?? repo.branch
                try await github.createBranch(owner: repo.owner, repo: repo.name, newBranch: name, fromRef: from)
                return success("Created branch \(name) from \(from).")

            default:
                throw AgentToolError.unknownTool(call.name)
            }
        } catch {
            return failure(error.localizedDescription)
        }
    }

    private static func require(_ arguments: [String: Any], _ key: String) throws -> String {
        guard let value = arguments[key] as? String else { throw AgentToolError.badArguments(key) }
        return value
    }

    // MARK: Prompt, history replay & tool definitions

    /// Where `ChatViewModel` saves attached images (kept in sync by
    /// convention — both sides live under Documents/attachments/).
    static let attachmentsDirectory: URL = {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("attachments", isDirectory: true)
    }()

    /// System prompt for the thinking (research) pass: understand the
    /// request, inspect what's relevant, end with an actionable plan.
    private static func thinkingSystemPrompt(repo: RepoRef?) -> String {
        var prompt = systemPrompt(repo: repo)
        prompt += """

        THINKING MODE: Before the real answer, research this request. Use the \
        read-only tools (git_read_file, git_list_files, git_log, git_diff, web_fetch, \
        web_search) to inspect the repository and, when helpful, external \
        documentation. Then write a concise plan: what you found, what you will \
        change, and in what order. Do not write files in this pass — planning only.
        """
        return prompt
    }

    private static func systemPrompt(repo: RepoRef?) -> String {
        var prompt = """
        You are Relaxion, a coding agent running natively on the user's iPhone. \
        You have no shell and no local filesystem — every file read, file edit, \
        and git operation you perform goes through the GitHub API via your tools. \
        Be concise. When you change a file, write a clear, conventional commit message. \
        You also have web_fetch and web_search tools — use them to check documentation \
        or look things up online instead of guessing. You DO have real-time web access \
        through these tools: if asked about something you're not certain of, a current \
        event, or any fact worth checking, call web_search or web_fetch immediately. \
        Never say you can't search or can't browse the web — you can, via those tools.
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
            var message = ZenChatMessage.user(t.text)
            let imageURLs = t.attachments.compactMap { attachment -> String? in
                guard attachment.kind == .image else { return nil }
                let url = Self.attachmentsDirectory.appendingPathComponent(attachment.fileName)
                guard let data = try? Data(contentsOf: url) else { return nil }
                return "data:image/jpeg;base64," + data.base64EncodedString()
            }
            if !imageURLs.isEmpty {
                message.images = imageURLs
            }
            return [message]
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

    private static func tool(
        _ name: String,
        _ description: String,
        _ parameters: [(name: String, type: ToolDefinition.ParameterType, description: String, required: Bool)]
    ) -> ToolDefinition {
        ToolDefinition(
            name: name,
            description: description,
            parameters: parameters.map {
                ToolDefinition.Parameter(name: $0.name, type: $0.type, description: $0.description, required: $0.required)
            }
        )
    }

    private static let toolDefinitions: [ToolDefinition] = [
        tool("git_read_file", "Read a text file from the repository at the session's branch.", [
            ("path", .string, "Repository-relative file path, e.g. Sources/App.swift", true)
        ]),
        tool("git_write_file", "Create or update a file and commit the change.", [
            ("path", .string, "Repository-relative file path.", true),
            ("content", .string, "The complete new file contents.", true),
            ("message", .string, "Commit message.", false)
        ]),
        tool("git_list_files", "List every file path in the repository at the session's branch.", []),
        tool("git_log", "List recent commits on the session's branch.", [
            ("limit", .integer, "Max commits to return (default 10).", false)
        ]),
        tool("git_diff", "Compare two refs (branches, tags, or commit SHAs) and list changed files.", [
            ("base", .string, "Base ref.", true),
            ("head", .string, "Head ref.", true)
        ]),
        tool("git_create_branch", "Create a new branch.", [
            ("name", .string, "New branch name.", true),
            ("from", .string, "Ref to branch from (defaults to the session's branch).", false)
        ]),
        tool("web_fetch", "Fetch a web page by URL and read its text — documentation, API references, articles.", [
            ("url", .string, "Full URL to fetch, e.g. https://developer.apple.com/documentation/swiftui", true)
        ]),
        tool("web_search", "Search the web (DuckDuckGo instant answers) and return summaries with links.", [
            ("query", .string, "Search query.", true)
        ])
    ]
}

/// Accumulates one turn's `TurnPart`s from provider events — merging
/// consecutive text deltas into a single trailing text part, and
/// upserting tool calls as they start/finish — while forwarding each
/// event to the UI callbacks. A tiny `@MainActor` class so the
/// `@Sendable` event closure can mutate it safely across awaits.
@MainActor
private final class TurnPartsBuilder {
    private(set) var parts: [TurnPart] = []

    /// All thinking-mode plan text accumulated so far.
    var thinkingText: String {
        parts.compactMap { part -> String? in
            if case .thinking(let s) = part { return s }
            return nil
        }.joined()
    }

    func apply(
        _ event: ProviderEvent,
        onTextDelta: @MainActor (String) -> Void,
        onThinkingDelta: @MainActor (String) -> Void,
        onToolCall: @MainActor (TurnPart.ToolCall) -> Void
    ) {
        switch event {
        case .textDelta(let delta):
            if case .text(let existing) = parts.last {
                parts[parts.count - 1] = .text(existing + delta)
            } else {
                parts.append(.text(delta))
            }
            onTextDelta(delta)
        case .reasoningDelta(let delta):
            // A model's own inline chain-of-thought during the main pass
            // (not the separate thinking-mode research pre-pass) still
            // lands in a `.thinking` part, so it renders as a collapsible
            // aside instead of raw text mixed into the reply.
            appendThinking(delta)
            onThinkingDelta(delta)
        case .toolCallStarted, .toolCallFinished:
            applyToolEvent(event, onToolCall: onToolCall)
        }
    }

    /// Same event flow as `apply`, but *all* text (both `textDelta` and
    /// `reasoningDelta`) lands in `.thinking` parts — this is the
    /// dedicated research pass itself, so there's no separate reply
    /// channel to keep it out of.
    func applyThinking(
        _ event: ProviderEvent,
        onThinkingDelta: @MainActor (String) -> Void,
        onToolCall: @MainActor (TurnPart.ToolCall) -> Void
    ) {
        switch event {
        case .textDelta(let delta), .reasoningDelta(let delta):
            appendThinking(delta)
            onThinkingDelta(delta)
        case .toolCallStarted, .toolCallFinished:
            applyToolEvent(event, onToolCall: onToolCall)
        }
    }

    private func appendThinking(_ delta: String) {
        if case .thinking(let existing) = parts.last {
            parts[parts.count - 1] = .thinking(existing + delta)
        } else {
            parts.append(.thinking(delta))
        }
    }

    private func applyToolEvent(
        _ event: ProviderEvent,
        onToolCall: @MainActor (TurnPart.ToolCall) -> Void
    ) {
        switch event {
        case .textDelta, .reasoningDelta:
            break // handled by apply/applyThinking, never routed here
        case .toolCallStarted(let request):
            let call = TurnPart.ToolCall(
                id: request.id,
                name: request.name,
                argumentsSummary: request.argumentsJSON,
                status: .running,
                resultSummary: nil
            )
            parts.append(.toolCall(call))
            onToolCall(call)

        case .toolCallFinished(let id, let succeeded, let summary):
            guard let index = parts.firstIndex(where: {
                if case .toolCall(let existing) = $0 { return existing.id == id }
                return false
            }), case .toolCall(var call) = parts[index] else { return }
            call.status = succeeded ? .succeeded : .failed
            call.resultSummary = summary
            parts[index] = .toolCall(call)
            onToolCall(call)
        }
    }
}
