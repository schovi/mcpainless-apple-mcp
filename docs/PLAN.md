# amcp – Apple MCP bridge: architecture plan

Open-source macOS tool, installed via Homebrew, that exposes an MCP server for Messages, Reminders and Notes. Built so anyone can read and verify the code. Working name: `amcp`.
Source Page: https://cursor.com/canvas/store-643af4c7-1435-4733-8f46-be90743be9f4/b1979008-2d59-42e5-80c4-ca954dc389b0

## Recommended path
Swift, signed and notarized app bundle distributed as a Homebrew Cask. Inside: a launchd daemon and helpers split by permission. Default is read-only, sending a message is confirmed by a native dialog, nothing leaves the machine.

## 3 decisions to make first
1. Identity and packaging: Cask with Developer ID signing, or formula built from source. Recommended: Cask (without a stable signature macOS drops TCC grants after every `brew upgrade`).
2. Permission split: one binary, or daemon + helpers as separate TCC subjects. Recommended: helpers from day one; only the read-only reader gets Full Disk Access.
3. License and OSS/paid boundary. Recommended: Apache-2.0 core; the paid app is only a client of the local API, core locks nothing.

## Goals / non-goals
Goals:
- MCP for Messages, Reminders, Notes, local on the Mac
- Auditable code: small, readable, reproducible build
- `brew install --cask amcp`, then `amcp doctor`
- Least privilege: per domain, read-only by default
- Stable tool API that survives macOS upgrades

Non-goals:
- Mass-market GUI (comes later in the paid app)
- Cloud, sync, remote access
- Private frameworks (IMCore etc.)
- UI automation as a primary path
- Writing to live SQLite databases

## Components
```
MCP client (Claude, Cursor…)
  -> stdio -> `amcp serve --stdio` (thin shim, no permissions)
  -> unix socket -> `amcpd` (LaunchAgent: MCP, policy, routing, audit)
      -> XPC -> Reminders helper (EventKit; TCC: Reminders)
      -> XPC -> Reader helper (SQLite read-only; TCC: Full Disk Access)
      -> XPC -> Actor helper (AppleScript templates; TCC: Automation)
                 -> (optional) Shortcuts for rich Notes writes
  -> Messages / Notes / Reminders
```
- `amcp` CLI: `serve`, `doctor`, `config`, `audit tail`, `grant` (opens the right System Settings pane).
- `amcpd`: long-running LaunchAgent registered via `SMAppService`; holds MCP session, policy, audit log.
- Helpers: separate signed bundles with own bundle ID and entitlements, so each is its own TCC subject.
- Reader never sends Apple Events. Actor never reads databases. One compromised part doesn't get everything.
- Why a daemon: a stdio server would get TCC attributed to the host app (Claude, Terminal), not to this tool.
- **Verify in spike:** TCC attribution for launchd agents and XPC services on real macOS 15 and 26. First task of Phase 0.

## Routing and fallbacks per operation
| Operation | Primary | Fallback |
|---|---|---|
| Reminders read/write | EventKit | AppleScript (flagged, subtasks) |
| Notes read | SQLite copy of `NoteStore.sqlite` | AppleScript `body` |
| Notes write (plain/HTML) | AppleScript template | – |
| Notes write (markdown, checklist) | Shortcuts / App Intents | AppleScript HTML (lossy) |
| Messages read | SQLite copy of `chat.db` | – |
| Messages send | AppleScript template | – (no UI automation) |

- Router is a capability → backend table, not if-else inside tools.
- Fallback is logged and reported in the response (`backend: "applescript"`, `lossy: true`).
- SQLite is read from a temp copy including `-wal` and `-shm`, never the live DB.
- Inspiration: iMCP (EventKit + SQLite), sweetrb/apple-notes-mcp (Notes via 3 backends), HanlunWang/apple-suite-mcp DESIGN.md (modular layer).

## MCP transports
- stdio (default): client runs `amcp serve --stdio`, which only forwards to the daemon socket.
- Streamable HTTP (optional): `127.0.0.1` only, off by default, bearer token in Keychain, `Origin` check.
- Unix socket `~/Library/Application Support/amcp/amcpd.sock`, mode 0600, peer UID check.
- MCP implementation: official Swift SDK `modelcontextprotocol/swift-sdk`.

## Permissions (TCC) and onboarding
| Helper | TCC service | Why |
|---|---|---|
| Reminders | Reminders (full access) | EventKit, macOS 14+ `requestFullAccessToReminders` |
| Reader | Full Disk Access | `~/Library/Messages/chat.db`, Notes group container |
| Actor | Automation → Messages, Notes | Apple Events, entitlement `automation.apple-events` |
| Contacts | Contacts | phone → name, `contacts_search` |

Onboarding:
1. `brew install --cask amcp` – installs app bundle, symlinks CLI.
2. `amcp doctor` – per domain: OK / missing / unsupported schema version.
3. `amcp grant messages` – triggers the prompt or opens the exact `x-apple.systempreferences:` pane.
4. `amcp config` – per-domain mode off / read / write, default read.
5. `amcp doctor --mcp-config claude` – prints the client JSON snippet.

## Security model
- Read-only default; write and send enabled explicitly per domain.
- Modes per domain: `off`, `read`, `write`, `write+confirm`. Messages confirms by default; `confirmSend: false` is an explicit choice for a Mac with no person at the screen.
- Send confirmation is a native dialog from the Actor, outside the LLM.
- No string-built scripts: compiled `.scpt` templates with `on run argv`, parameters as arguments.
- Optional recipient allowlist and send rate limit.
- Audit log (JSONL, append-only, local): tool, args (hashed or redacted), backend, result.
- No network egress: helpers without network entitlements, no telemetry, verifiable via `nettop`.
- Message/note content is untrusted input; responses mark it (prompt injection: read + send = risk).
- Reproducible build: CI publishes a hash, the user verifies it against the brew artifact.
- `SECURITY.md` and `THREAT_MODEL.md` say what is read, where it goes, and what is never done.

Send flow: client `messages_send(to, text)` → amcpd policy + allowlist + audit → XPC prepare to Actor → native dialog with preview → user clicks Send → sent/denied → result to client.

## MCP tools
| App | Read | Write (opt-in) |
|---|---|---|
| Reminders | `reminders_lists`, `reminders_search`, `reminders_get` | `reminders_create`, `reminders_update`, `reminders_complete`, `reminders_delete`* |
| Notes | `notes_folders`, `notes_search`, `notes_get` (markdown) | `notes_create`, `notes_append`, `notes_move`, `notes_delete`* |
| Messages | `messages_chats` (`contact` filter), `messages_thread`, `messages_search` | `messages_send` (always confirm), `messages_send_file`* |
| Contacts | `contacts_search`; sender and participant names in Messages | – |
| System | `amcp_status`, `amcp_capabilities` | – |

`*` = off in v1. A tool the policy doesn't allow does not appear in `tools/list` at all.

## Homebrew distribution
- Tap: own `homebrew-tap` (official homebrew-cask later).
- Primary: Cask with signed + notarized `amcp.app` containing the helpers.
- For auditors: formula `amcp-src` builds from source, ad-hoc signed, TCC resets after upgrade.
- Why Cask: TCC binds grants to the designated requirement (Team ID + bundle ID), so they survive upgrades.
- Service: `SMAppService` from the app, or `brew services` only for the formula variant.
- Upgrade: Cask `postflight` restarts the daemon; `doctor` verifies permissions.

## Language: Swift
- EventKit, XPC, `SMAppService`, NSAppleScript natively, no bridge.
- One signed binary, no runtime: clear TCC identity, small audit surface.
- Official MCP Swift SDK and the proven iMCP pattern.
- Alternatives: Python/TypeScript (TCC granted to the interpreter, supply chain), Rust (EventKit/XPC via `objc2` is laborious).

## Repo layout
- `Package.swift`
- `Sources/AMCPCore`: models, policy, router, audit
- `Sources/AMCPServer`: MCP, stdio + HTTP
- `Sources/amcp`: CLI (`serve`, `doctor`, `config`, `grant`, `audit`)
- `Sources/RemindersBackend`: EventKit
- `Sources/MessagesReader`: `chat.db`, `attributedBody` (typedstream) decoder
- `Sources/NotesReader`: `NoteStore.sqlite`, gzip + protobuf → markdown
- `Sources/ScriptActor`: template runner, `Resources/Scripts/*.applescript`
- `Helpers/`: Xcode targets for the three helper bundles + entitlements
- `Shortcuts/`: exported `.shortcut` files for rich Notes
- `Fixtures/macos-14|15|26/`: anonymized DBs
- `packaging/`: cask, formula, notarize and reproducible build scripts
- `docs/`: `DESIGN.md`, `SECURITY.md`, `THREAT_MODEL.md`

## Testing
- Unit tests: router, policy, audit-log redaction.
- Golden tests of decoders against fixture DBs per macOS version.
- Fuzzing typedstream and protobuf decoders (untrusted data).
- MCP schema contract tests, MCP Inspector check.
- Integration on a self-hosted Mac or VM (Tart) with TCC via a PPPC profile; GitHub runners can't grant TCC.
- Manual release checklist: clean user, install, `doctor`, upgrade, permissions retained.

## macOS versions
- Feature detection instead of version numbers: `PRAGMA table_info`, presence of columns/tables.
- Capability map per schema shown in `doctor` and `amcp_capabilities`.
- Fail closed: an unknown schema disables the tool, no guessing.
- AppleScript dictionary verified at startup (e.g. `note link` missing on macOS 26).
- Support: macOS 14+. Semver covers the tool API, not internal backends.

## Roadmap
| Phase | Content |
|---|---|
| Phase 0 · spike | TCC attribution daemon/helper, stdio shim, Reminders read |
| v0.1 · MVP | Reminders R/W, Notes read, Messages read, `doctor`, audit, Cask |
| v0.2 | Messages send with native confirm, Notes write via templates, policy file |
| v0.3 | Notes markdown via Shortcuts, HTTP transport, Contacts |
| v1.0 | Reproducible builds, threat model, fixtures 14–26, stable tool API and local API |

## Paid app integration later
- The paid app is a client of the same daemon via socket/XPC, with no own path to data.
- Variant A: the app requires an installed `amcp` (hackers).
- Variant B: the app embeds the same signed helpers; hash verifiable against the OSS release.
- Boundary: core (access, policy, audit) is Apache-2.0; paid = UI, onboarding, smart workflows, multi-device.
- The daemon exposes a versioned local API (`v1`); the app only consumes it.

## Sources
- https://github.com/mattt/iMCP
- https://github.com/sweetrb/apple-notes-mcp
- https://github.com/FradSer/mcp-server-apple-events
- https://github.com/MrGo2/icloud-mcp
- https://github.com/JonathanRReed/Apple-MCPs
- https://github.com/54yyyu/pyapple-mcp
- https://github.com/HanlunWang/apple-suite-mcp
- https://github.com/supermemoryai/apple-mcp
- https://github.com/modelcontextprotocol/swift-sdk
- https://docs.brew.sh/Cask-Cookbook
