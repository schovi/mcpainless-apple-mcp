# Development implementation

## Choices

SwiftPM modules follow `PLAN.md`; a user LaunchAgent hosts MCP sessions and supervises two subprocess backends.
The CLI relays stdio over a same-user Unix socket, with an explicit in-process fallback.
The TCC spike found launcher attribution: T3 for direct execution, and amcpd for agent-launched helpers.
Separate executables narrow responsibilities but do not provide independent TCC grants in this unsigned topology.

The official MCP Swift SDK is pinned to 0.12.1 in `Package.swift` and `Package.resolved`.
System SQLite, zlib and EventKit avoid additional backend dependencies.
Apache-2.0 covers this repository; dependencies retain their own licenses.

## Implemented

- `AMCPCore`: JSON models, per-domain policy, capability table, redacted JSONL audit and private SQLite snapshots.
- `AMCPServer`: official SDK, stdio, tool schemas, dispatch, status and capability reporting.
- `RemindersBackend`: EventKit lists, search, get, create, update and complete.
- `NotesReader`: folders, title/body search and gzip/protobuf body extraction.
- `MessagesReader`: chats, thread, decoded-text search and a bounded attributedBody decoder.

`AMCPOnboarding` adds a native SwiftUI form in an AppKit utility window. See `SETUP.md`.
`amcp setup` prepares an unsigned local app with four companion binaries and Reminders usage metadata.
The app's `amcpd` executable hosts the setup window, or runs headless when launchd passes `--daemon`.
Domain choices persist through the existing policy API; permission actions stay disabled while choices are unsaved.
Only an explicit Reminders button invokes EventKit consent. FDA settings, Finder reveal and a daemon-path copy guide manual access.
Saving, checking access and starting the service never request consent. The MCP transport never opens setup.
The setup window's service button migrates AMCP's agent to the bundled executable path.
App-to-agent grant inheritance and upgrade retention remain unverified; the original TCC spike tested unbundled binaries.

`amcp serve --stdio` connects to `amcpd.sock`; only ENOENT/ECONNREFUSED permit fallback.
`--in-process` explicitly selects the original mode. Other socket failures stop the CLI.
The socket uses mode 0600 inside a private directory. Both peers verify the same UID with `getpeereid`.
A per-root file lock prevents competing daemons. Each connection owns a separate MCP session.
The transport drains pending responses after stdin closes.
SDK 0.12.1 dispatches requests in child tasks, so its default completion wait alone loses piped replies.

`amcp doctor` uses the daemon when available, otherwise the current process.
`--helpers` tests direct subprocess helpers; `--in-process` selects the current process.
Checks inspect EventKit authorization and required schema columns without requesting permissions.
The daemon dispatches helper requests over inherited pipes. Helpers recheck policy and domain ownership.
`amcp install-agent` writes a mode-0600 launchd plist and registers it in the GUI user session.
It waits for socket readiness and rolls back a failed start. `uninstall-agent` unloads and removes only its own plist.
Audit data, logs and a possible stale socket remain after uninstall; the next daemon removes a stale owned socket.
The plist template is under `packaging/launchd`. No SMAppService registration or signed bundle is provided.
`amcp doctor --mcp-config claude` prints client configuration.
`amcp config` reads policy; `amcp config <domain> <mode>` persists changes.
Modes are `off`, `read` and `write`; each domain defaults to `read`.
Only Reminders implements writes. Messages and Notes remain read-only under every mode.
Policy reloads for listing and dispatch. Disabled tools disappear and direct calls fail.
Unsupported SQLite schemas hide that domain's tools. Missing access remains discoverable through errors and doctor.

Each tool call appends admission and outcome records, with every argument redacted.
Audit admission failure blocks execution. The log uses append mode, file locking and mode 0600.
A log failure after a Reminders save cannot roll back that save; check the reminder before retrying a failed create.

## Reader limits

Readers copy the database and existing `-wal`/`-shm` files into a random mode-0700 directory.
Files use mode 0600. Source metadata must remain unchanged during copying.
Readers open only that copy with `SQLITE_OPEN_READONLY`, enable `query_only`, and run `quick_check`.
A copy that overlaps a write is retaken up to five times; an invalid copy fails as unavailable, never as an unsupported schema. Cleanup removes temporary files on normal completion.
An abrupt process termination can leave copies behind; this build provides no crash cleanup or secure erasure.
These checks reduce copy races; they do not create an atomic snapshot of a running application's files.

Notes requires the known `ZICCLOUDSYNCINGOBJECT` / `ZICNOTEDATA` column set.
Locked notes refuse body access. Deleted rows stay hidden.
`notes_get` returns plain text as lossy Markdown, with attachment placeholders and explicit limitations.
Rich formatting, tables and attachment contents are deferred.
`notes_search` matches titles or decoded bodies from one snapshot, paging by note identifier before applying the result limit.
Locked bodies never enter search decoding. Missing and unsupported bodies contribute explicit incomplete-search counts.
Metadata-only listing avoids body blobs. Search results report scan completion separately from body availability.

Messages requires the columns used by the reader, rather than a macOS version number.
The decoder reads the leading NSString in little-endian typedstream v4; it never instantiates archived objects.
Unsupported bodies report `decode_error` in threads and cannot match text searches.
Dates remain raw Apple nanoseconds with an explicit unit. Attachments and edits are deferred.
Search scans decoded bodies in pages; large libraries can be slow. Results have a 200-item maximum.

## Verification and deferred work

Tests use generated SQLite fixtures under `Fixtures/synthetic`, synthetic NSArchiver output and an in-memory Reminders writer.
WAL tests keep a synthetic database open and verify that snapshots leave all source files unchanged.
These fixtures establish decoder contracts, not compatibility with every macOS 14, 15 or 26 schema.
Live read-only probes ran on workhorse. All live domains required permissions; no content was printed.
No live Reminders writes ran. Agent/helper integration tests use synthetic databases and disable Reminders.

The TCC experiment has actual denied/preflight findings: see `TCC_SPIKE.md`.
A production grant matrix, XPC bundles, independent permission identities, signing and Cask releases remain deferred.
`packaging/homebrew` generates a concrete local source formula from a committed tarball; nothing is published.
`ScriptActor`, Shortcuts, Notes writes, Messages sends, audit-tail CLI and HTTP have no implementation.
Onboarding UI is implemented, but its real consent dialogs and interactive appearance/accessibility checks remain manual.
LaunchAgent install/uninstall ran for verification. No permission grants, signing credentials or publishing ran.
`live-smoke` prints only bounded row counts and status, through the daemon or explicit fallback mode.

## Decoder references

The protobuf field path follows the [Notes parser schema](https://github.com/threeplanetssoftware/apple_cloud_notes_parser/blob/master/proto/notestore.proto).
The reader queries follow the [Notes parser's store fields](https://github.com/threeplanetssoftware/apple_cloud_notes_parser/blob/master/lib/AppleNoteStore.rb).
The implementation uses independently written extraction code, not copied parser code.
The synthetic typedstream archives come from Foundation's NSArchiver; no user archives enter fixtures.
