# Development implementation

## Choices

SwiftPM modules follow `PLAN.md`; one process hosts the CLI, MCP server and backends.
This keeps the first build usable before signed helper identities and TCC attribution are verified.
The process boundary is deferred, not a security boundary this build provides.

The official MCP Swift SDK is pinned to 0.12.1 in `Package.swift` and `Package.resolved`.
System SQLite, zlib and EventKit avoid additional backend dependencies.
Apache-2.0 covers this repository; dependencies retain their own licenses.

## Implemented

- `AMCPCore`: JSON models, per-domain policy, capability table, redacted JSONL audit and private SQLite snapshots.
- `AMCPServer`: official SDK, stdio, tool schemas, dispatch, status and capability reporting.
- `RemindersBackend`: EventKit lists, search, get, create, update and complete.
- `NotesReader`: folders, title search and gzip/protobuf body extraction.
- `MessagesReader`: chats, thread, decoded-text search and a bounded attributedBody decoder.

`amcp serve --stdio` runs in process. Its transport drains pending responses after stdin closes.
SDK 0.12.1 dispatches requests in child tasks, so its default completion wait alone loses piped replies.

`amcp doctor` checks EventKit authorization and required schema columns without requesting permissions.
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
A moving or invalid copy fails; the caller can retry. Cleanup removes temporary files on normal completion.
An abrupt process termination can leave copies behind; this build provides no crash cleanup or secure erasure.
These checks reduce copy races; they do not create an atomic snapshot of a running application's files.

Notes requires the known `ZICCLOUDSYNCINGOBJECT` / `ZICNOTEDATA` column set.
Locked notes refuse body access. Deleted rows stay hidden.
`notes_get` returns plain text as lossy Markdown, with attachment placeholders and explicit limitations.
Rich formatting, tables and attachment contents are deferred. `notes_search` searches titles only.

Messages requires the columns used by the reader, rather than a macOS version number.
The decoder reads the leading NSString in little-endian typedstream v4; it never instantiates archived objects.
Unsupported bodies report `decode_error` in threads and cannot match text searches.
Dates remain raw Apple nanoseconds with an explicit unit. Attachments and edits are deferred.
Search scans decoded bodies in pages; large libraries can be slow. Results have a 200-item maximum.

## Verification and deferred work

Tests use generated SQLite fixtures under `Fixtures/synthetic`, synthetic NSArchiver output and an in-memory Reminders writer.
WAL tests keep a synthetic database open and verify that snapshots leave all source files unchanged.
These fixtures establish decoder contracts, not compatibility with every macOS 14, 15 or 26 schema.
Live TCC access and live Reminders writes were not tested.

Phase 0's TCC experiment remains open: see `TCC_SPIKE.md`.
The stdio service and Reminders read implementation are present; the daemon-forwarding shim is deferred.
LaunchAgent registration, Unix socket, XPC helpers, signing and release packaging remain deferred.
`ScriptActor`, Shortcuts, Notes writes, Messages sends, grant UI, audit-tail CLI and HTTP have no implementation.
Packaging files are templates only. No service registration, signing, publishing or permission changes run during this pass.

## Decoder references

The protobuf field path follows the [Notes parser schema](https://github.com/threeplanetssoftware/apple_cloud_notes_parser/blob/master/proto/notestore.proto).
The reader queries follow the [Notes parser's store fields](https://github.com/threeplanetssoftware/apple_cloud_notes_parser/blob/master/lib/AppleNoteStore.rb).
The implementation uses independently written extraction code, not copied parser code.
The synthetic typedstream archives come from Foundation's NSArchiver; no user archives enter fixtures.
