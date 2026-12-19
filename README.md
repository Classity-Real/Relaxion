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
- runs an actual LLM **on the phone** by default, via
  [MLX](https://github.com/ml-explore/mlx-swift-lm): open-weights
  checkpoints (Qwen2.5-Coder 1.5B, Qwen3 1.7B/4B, 4-bit) are downloaded
  once from Hugging Face, cached on device, and then generate every
  token locally on the GPU — no server, no API key, works offline.
  Requires an **A14 GPU or newer (iPhone 12+, `apple7` family or
  higher)**: MLX's Metal kernels crash the process on A12/A13 GPUs
  (upstream `ml-explore/mlx-swift#526`), so the app checks
  `supportsFamily(.apple7)` up front and never touches MLX on older
  devices. Those devices use the second on-device backend instead:
  **llama.cpp** (`mattt/llama.swift`, prebuilt XCFramework) running
  the same model class from GGUF on **CPU** (`n_gpu_layers = 0`) —
  slower, but fully local and works on any arm64 iPhone. Note the
  llama.cpp XCFramework has no iOS Simulator slice, so the app builds
  for physical devices only.
  [OpenCode Zen](https://opencode.ai/docs/zen) cloud models remain
  available as an alternative backend in the model picker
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
    LLM/            ModelProvider protocol + ZenProvider (cloud) + LocalMLXProvider (MLX, A14+) + LlamaProvider/LlamaEngine (llama.cpp GGUF, CPU — pre-A14)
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
2. Hand it to the session's `LLMProvider`, which streams one assistant
   turn as provider events (text deltas, tool-call started/finished) so
   the UI updates token-by-token:
   - **On-device (default):** `LocalMLXProvider` runs the weights
     locally with MLX's `ChatSession`, which parses tool calls itself
     and dispatches them back through `AgentEngine`'s executor.
   - **Cloud:** `ZenProvider` streams OpenCode Zen (SSE,
     OpenAI-compatible `/v1/chat/completions`) and loops itself.
3. Tool calls run against `GitHubService` (`git_read_file`,
   `git_write_file`, `git_list_files`, `git_log`, `git_diff`,
   `git_create_branch`) — identically for both backends — and their
   results feed back into the same conversation.
4. Stop once the model finishes with plain text (hard cap: 8 tool rounds
   per turn, enforced for every provider).

On-device model weights are downloaded once from Hugging Face
(`mlx-community/*`, Apache-2.0) and cached by MLX's Hub downloader;
concurrent loads are single-flight, and only one model is resident in
memory at a time. Sessions record on-device models as
`local/<hub-id>` in `AgentSession.model` (see `LocalModelStore`).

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

Requires iOS 17+, Xcode 16.3+ (the pinned `mlx-swift-lm` 2.31.3 needs
swift-tools 6.1; jumping to its 3.x line requires swift-tools 6.2 and a
newer macOS/Xcode than the CI runner has — see the note in
`project.yml`). No special entitlements, no local network permission.
Requests Relaxion makes: `opencode.ai` / `api.github.com` over HTTPS,
plus a one-time weights download per on-device model from
`huggingface.co`. On-device inference itself needs no network at all.
Command-line builds additionally need the Metal Toolchain
(`xcodebuild -downloadComponent MetalToolchain` — MLX compiles shaders
and Xcode 26 no longer bundles it) and `-skipPackagePluginValidation
-skipMacroValidation` on the `xcodebuild` invocation (mlx-swift's
`CudaBuild` plugin can't prompt interactively in CI; opening the
project in Xcode.app and trusting the plug-in once is the GUI
equivalent).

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
