# Development implementation

## Choices

SwiftPM modules follow `PLAN.md`; a user LaunchAgent hosts MCP sessions and supervises two subprocess backends.
The CLI holds the MCP session and calls the daemon over a same-user Unix socket, one connection per request. In-process mode is explicit only.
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

`amcp serve --stdio` answers the MCP handshake itself and forwards `tools/list` and `tools/call` to `amcpd.sock`.
It waits up to 10 seconds for a starting daemon, then returns a tool error that names the fix. There is no silent in-process fallback:
that mode ran with the MCP client's permissions, so a stopped service looked like a missing permission.
A read that loses its connection is sent again once. A write is not; its error says the outcome is unknown.
With the daemon down, `tools/list` comes from the policy file, so the session works once the daemon is back.
`--in-process` explicitly selects the original mode.
The setup window starts a stopped service when it opens, and shows Ready only while the service runs.
macOS identifies a process by its executable on disk. After an install replaces that file, the old process fails every permission check.
The daemon therefore checks its executable every 2 seconds and exits when it changed; launchd starts the new build.
The setup window does the same and reopens the new app. `make reinstall` builds first, stops, swaps the bundle, then starts the service.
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
Reminders and Messages implement writes. Notes remains read-only under every mode.
Policy reloads for listing and dispatch. Disabled tools disappear and direct calls fail.
Unsupported SQLite schemas hide that domain's tools. Missing access remains discoverable through errors and doctor.

Each tool call appends admission and outcome records, with every argument redacted.
Audit admission failure blocks execution. The log uses append mode, file locking and mode 0600.
A log failure after a Reminders save cannot roll back that save; check the reminder before retrying a failed create.

## Reader limits

Readers copy the database and existing `-wal`/`-shm` files into a random mode-0700 directory.
Files use mode 0600. Source metadata must remain unchanged during copying.
Readers open only that copy with `SQLITE_OPEN_READONLY`, enable `query_only`, and run `quick_check`.
The Messages schema check skips `quick_check`: it reads no content, and the check took 0.8 seconds on a real 151 MB library.
`amcp_status` runs its four domain checks side by side.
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
Dates are ISO 8601 in the local time zone; rows from old systems that store seconds are converted too.
Each message has a `kind`: `message`, `reaction` (with `reaction` and `reaction_to`), `reaction_removed`, `system`, `app`, `attachment` or `unsent`.
The optional columns behind `kind` are detected per database. Placeholder characters (U+FFFC, U+FFFD) are removed from text.
`edited` marks changed text and `reply_to` holds the id of the answered message. `attachments` lists name, type and size; file content is never read.
`unsent` is inferred from an edit date with no text left. A partly unsent message shows as edited.
`messages_chats` reports `is_group`. With a `contact` filter, one-to-one chats come before group chats.
Search pages on the message row id with a fixed join order, lists each message once, and stops after 20 seconds.
An unfinished search returns `scan_complete: false` and `next_cursor`. A full scan of 300,000 synthetic messages takes 2 seconds; the earlier query plan did not finish in 60.
The daemon loads the contact index at start, because reading every contact took 3.4 seconds on a real library and every Messages call needs the names.
An index older than two minutes is still served at once and replaced in the background. A lookup that finds nothing in such an index waits for a new one.
Child processes are awaited with a bounded wait: `Process.waitUntilExit` was seen to block after the child had exited.

## Verification and deferred work

Tests use generated SQLite fixtures under `Fixtures/synthetic`, synthetic NSArchiver output and an in-memory Reminders writer.
WAL tests keep a synthetic database open and verify that snapshots leave all source files unchanged.
These fixtures establish decoder contracts, not compatibility with every macOS 14, 15 or 26 schema.
Live read-only probes ran on workhorse. All live domains required permissions; no content was printed.
No live Reminders writes ran. Agent/helper integration tests use synthetic databases and disable Reminders.

The TCC experiment has actual denied/preflight findings: see `TCC_SPIKE.md`.
A production grant matrix, XPC bundles, independent permission identities, signing and Cask releases remain deferred.
`packaging/homebrew` generates a concrete local source formula from a committed tarball; nothing is published.
`ScriptActor`, Shortcuts, Notes writes, audit-tail CLI and HTTP have no implementation.

## Messages send

`messages_send` exists only with `messages: write` and a running daemon. In-process mode has no confirmation dialog and lists no send tool.
The reader helper resolves the target from a private copy and records the highest message row id.
A one-person chat is addressed by its handle. On macOS 26 a send to such a chat id can report success and deliver nothing.
The daemon then runs the bundled `amcpd --confirm-send`, which shows recipient, service and full text.
After a click on Send the daemon runs `/usr/bin/osascript` with the fixed template in `MessageSender.script`.
With `confirmSend: false` in the policy the daemon skips the dialog and runs the script at once, for a Mac with no person at the screen.
The audit log then records `unconfirmed`, `amcp_status` reports `send_confirmation: false`, and the tool description tells the model that nobody confirms.
The reader then looks for a new outgoing row with the same text for that chat or handle, for up to 8 seconds.
Status is `delivered`, `sent`, `pending` or `failed` from that row. No row gives `outcome_unknown`.
A row without a conversation is reported as `failed`. A script error with no row is an error that says nothing was sent.
No recipient allowlist or rate limit exists; the dialog is the control, and without it the policy switch is the only one. Attachments are not supported.
Tests replace the dialog and the script. No real message, live dialog answer or Automation grant ran during implementation.
The template compiles against the Messages dictionary of macOS 27.0.1. Its behavior on macOS 14, 15 and 26, and group sends by chat id, are unverified.
Onboarding UI is implemented, but its real consent dialogs and interactive appearance/accessibility checks remain manual.
LaunchAgent install/uninstall ran for verification. No permission grants, signing credentials or publishing ran.
`live-smoke` prints only bounded row counts and status, through the daemon or explicit fallback mode.

## Decoder references

The protobuf field path follows the [Notes parser schema](https://github.com/threeplanetssoftware/apple_cloud_notes_parser/blob/master/proto/notestore.proto).
The reader queries follow the [Notes parser's store fields](https://github.com/threeplanetssoftware/apple_cloud_notes_parser/blob/master/lib/AppleNoteStore.rb).
The implementation uses independently written extraction code, not copied parser code.
The synthetic typedstream archives come from Foundation's NSArchiver; no user archives enter fixtures.
