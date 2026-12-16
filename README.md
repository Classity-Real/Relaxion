# Relaxion

An open-source, native iOS client for [opencode](https://opencode.ai) — nothing
else, no cross-platform layer, no web wrapper. Dark mode only, iPhone only.

## What this is

opencode runs as a local HTTP server (`opencode service start`) that your
terminal/editor talk to. Relaxion is a SwiftUI app that talks to that same
server over the network, so you can start a session on your computer and
keep steering it — reading diffs, replying, approving tool calls — from
your phone.

## Status

Early scaffold. The networking layer, data models, and three core screens
(pairing, session list, chat) are implemented against opencode's published
OpenAPI spec (`opencode.ai/docs/openapi.json`). Not yet in the App Store;
build it yourself (below).

## Architecture

```
Relaxion/
  App/              App entry point, dark-only theme tokens
  Core/
    Auth/           Keychain storage, QR pairing flow
    Models/         Session, Message, Part — mirrors opencode's OpenAPI schemas
    Networking/      APIClient (REST), SSEClient (event streams), OpenCodeService
    Store/          AppEnvironment (shared app state)
  Features/
    Onboarding/     QR / manual pairing screen
    Sessions/       Session list
    Chat/           Message thread + composer
    Settings/       Connected-server info, disconnect
```

### How it talks to opencode

- **Pairing**: opencode's `POST /api/pair` mints a short-lived code, shown
  as a QR code by `opencode service start`. Relaxion scans it (or accepts
  manual entry of a server address + code), hits
  `GET /auth/connect/{code}`, and stores the returned session token in the
  Keychain (`Core/Auth/KeychainStore.swift`, `PairingService.swift`).
- **Sessions & messages**: plain REST — `GET/POST /api/session`,
  `GET /api/session/{id}/message`, `POST /api/session/{id}/prompt` (see
  `OpenCodeService.swift`). Sending a prompt returns once it's queued; the
  reply streams in separately.
- **Live updates**: opencode exposes two SSE streams. Relaxion uses the
  durable, resumable one —
  `GET /api/experimental/session/{id}/log?after=<cursor>&follow=true` — per
  open chat, so a dropped connection resumes instead of losing events
  (`SSEClient.swift`, `SessionEventStream.swift`). The volatile
  app-wide `/api/event` bus isn't wired up yet (see Roadmap).

A known gap: opencode's docs describe the pairing token as "a session
token to use as the password" without naming the exact auth scheme.
`APIClient` currently sends it as HTTP Basic auth (empty username, token
as password). If a real server expects a bearer header instead, that's a
one-line change in `APIClient.authorizationHeaderValue`.

## Building

Xcode projects aren't diffable or mergeable, so this repo ships only
source + [XcodeGen](https://github.com/yonaskolb/XcodeGen) config
(`project.yml`), not a `.xcodeproj`.

```sh
brew install xcodegen
xcodegen generate
open Relaxion.xcodeproj
```

Requires iOS 17+, Xcode 15+. Run on a real iPhone (or the simulator) on
the same network as the machine running `opencode service start`; the
camera permission is only needed if you pair by scanning.

## Roadmap

- [ ] Global `/api/event` bus for cross-session badges/notifications
- [ ] File diff viewer (`GET /api/session/{id}/diff`)
- [ ] Model/agent picker backed by `GET /api/model`, `GET /api/provider`
- [ ] Tool-call permission prompts (`session.permission.*` events)
- [ ] Multiple remembered servers
- [ ] Push notifications when a background session finishes

## License

See [LICENSE](LICENSE).
