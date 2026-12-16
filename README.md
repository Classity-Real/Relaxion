# Relaxion

An open-source, **fully native** iOS coding agent. No desktop opencode
process, no pairing, no server to run anywhere — Relaxion runs its own
agent loop on your iPhone and talks straight to the internet. Dark mode
only, iPhone only.

## What this is (and isn't)

Earlier drafts of this app treated the phone as a *remote control* for an
opencode server running on your computer (QR-code pairing, `/api/session`,
etc.). That's gone. Relaxion now:

- reimplements opencode's tool-calling agent loop itself, in Swift
  (`AgentEngine`) — there's nothing to pair with, because there's no
  separate process
- calls [OpenCode Zen](https://opencode.ai/docs/zen) directly for
  inference, using its free models (DeepSeek V4.1 Flash Free, Big Pickle,
  etc.). Those still require a free OpenCode account to get an API key —
  Zen has no fully anonymous tier — but that's one sign-in to opencode.ai,
  not your own Anthropic/OpenAI key and not a desktop server
- does every file read, file edit, and git operation through the **GitHub
  API** (`GitHubService`), since iOS has no shell and no real working
  tree to run `git` against. Reading a file, writing+committing a file,
  listing history, diffing two refs, and branching are all real,
  implemented operations — just over HTTPS to api.github.com instead of a
  local `git` binary

This means: no local-on-device filesystem project support yet (that would
need an embedded git implementation like libgit2 — see Roadmap), and no
arbitrary code execution (iOS can't run untrusted binaries; running tests
would need a remote sandbox like GitHub Actions — also Roadmap).

## Status

Early scaffold — networking, the agent loop, and the three core screens
(connect, session list, chat) are implemented. Not in the App Store yet;
build it yourself (below).

## Architecture

```
Relaxion/
  App/              Entry point, dark-only theme tokens
  Core/
    Agent/          AgentEngine (the tool-calling loop) + GitHubService (its tools)
    Auth/           Keychain storage for the OpenCode key + GitHub token
    Models/         AgentSession / ChatTurn / TurnPart — all local, nothing server-shaped
    Networking/      OpenCodeZenClient (REST + SSE), SSEClient (generic parser)
    Store/          AppEnvironment, SessionStore (sessions persist as local JSON)
  Features/
    Onboarding/     Connect screen — paste an OpenCode API key, nothing else required
    Sessions/       Session list + "new session" (pick a model, optionally attach a repo)
    Chat/           Message thread + composer
    Settings/       Connected accounts, disconnect
```

### The agent loop

`AgentEngine.run` is Relaxion's reimplementation of opencode's core loop,
not a client for opencode's own loop:

1. Build the message list: a system prompt + full turn history.
2. Stream a chat completion from OpenCode Zen
   (`OpenCodeZenClient.streamChatCompletion`, SSE, OpenAI-compatible
   `/v1/chat/completions`), yielding text deltas and tool-call deltas as
   an `AsyncThrowingStream` so the UI updates token-by-token.
3. If the model asked for a tool call, run it against `GitHubService`
   (`git_read_file`, `git_write_file`, `git_list_files`, `git_log`,
   `git_diff`, `git_create_branch`), feed the result back as a `tool`
   message, and go to step 2.
4. Stop once the model finishes with plain text.

### Credentials

Two, both pasted in by hand (no OAuth app registration needed):

- **OpenCode API key** — from opencode.ai, required to use Relaxion at
  all (gates `RootView`). Verified against `GET /v1/models` before being
  saved.
- **GitHub personal access token** (`repo` scope) — optional until a
  session needs to touch an actual repository; added later from Settings
  if skipped at first run.

Both live in the Keychain (`KeychainStore`), never in UserDefaults or the
session JSON.

## Building

Xcode projects aren't diffable or mergeable, so this repo ships only
source + [XcodeGen](https://github.com/yonaskolb/XcodeGen) config
(`project.yml`), not a `.xcodeproj`.

```sh
brew install xcodegen
xcodegen generate
open Relaxion.xcodeproj
```

Requires iOS 17+, Xcode 15+. No special entitlements, no local network
permission — every request Relaxion makes goes to `opencode.ai` or
`api.github.com` over plain HTTPS.

## CI build (no Mac required to produce an .ipa)

`.github/workflows/build.yml` builds Relaxion on a [Namespace](https://namespace.so)
macOS runner (`nscloud-macos-sequoia-arm64-6x14`) on every push to `main`,
and uploads an **unsigned** `Relaxion-unsigned.ipa` as a workflow artifact
— no Apple Developer account, no secrets, nothing to configure.

"Unsigned" means it can't be installed straight off the artifact page —
iOS refuses to run an app with no valid signature. To actually get it on
your phone from this build, resign it yourself with one of:

- **[Sideloadly](https://sideloadly.io/)** (Mac/Windows) — drag the
  `.ipa` in, sign in with your free Apple ID, plug in your iPhone, install.
  Simplest option if you don't have Xcode.
- **[AltStore](https://altstore.io/)** — similar free-Apple-ID resigning,
  plus it can auto-refresh the 7-day signature over Wi-Fi so you don't
  have to replug every week.
- **Xcode**, if you do have a Mac — open the unsigned `.app` inside the
  `.ipa`, or just build straight from source with your own signing team
  (see *Building*, above) and skip CI entirely.

A paid Apple Developer account isn't needed for any of this; it would
only be required to produce an already-signed `.ipa` for TestFlight or
ad-hoc distribution to other people's devices.

## Roadmap

- [ ] On-device local project support via an embedded git library
      (libgit2/SwiftGit2), as an alternative to GitHub-API-only repos
- [ ] Remote test/build execution via GitHub Actions, surfaced in-chat
- [ ] Model-agnostic: let users bring their own Anthropic/OpenAI key
      alongside Zen's free models
- [ ] Multi-file commits (one commit touching several files) via the git
      data API, instead of one commit per `git_write_file` call
- [ ] Push notifications when a long-running session finishes
- [ ] Session diff viewer with syntax highlighting

## License

See [LICENSE](LICENSE).
