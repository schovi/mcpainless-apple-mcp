# AMCP reliability plan

Status: decisions accepted 2026-11-12. Phase 0, phase 8, and phase 1 items 4 and 5 are done. Extends `PLAN.md`. Priority: reads first, writes second, setup UX in parallel.

## Target

99.99% is a measured number, not a claim. The definition:

- With permissions granted, 9,999 of 10,000 tool calls return a **correct and complete** result, or a **typed error with a fix**, before the deadline.
- Zero silent wrong data. Incomplete data always says so (`scan_complete`, `truncated`, `decode_error`).
- Zero hangs. Every backend step has a deadline.
- A daemon restart, an app update, or a permission change never kills a client session.

Proof comes from the verification track in the last section, not from code review.

## What discovery found

Evidence from this Mac (macOS 27.0.1), the code, and web research. Sources are at the end.

### Measured

| Probe | Result |
|---|---|
| Baseline | `swift build` and 47 tests pass |
| Live `amcp doctor` through the daemon | 1.8 s |
| Live count probe, 3 tools | 2.2 s. `chat.db` is 151 MB |
| Same calls on synthetic fixtures | 20-35 ms per call. Process spawn and IPC are not the cost. Real data is |
| `PRAGMA quick_check` on a 154 MB synthetic database | 0.06 s. On the real 151 MB `chat.db` it takes 0.8 s, which is most of a Messages read |
| Private copy without a valid `-shm` | Opens read-only and sees all WAL rows. A copy without `-wal` silently loses rows |
| Installed signature | `Apple Development` certificate. The designated requirement pins that certificate's name |
| Installed bundle | Has no `amcp-contacts-helper`. It predates the Contacts commit |

### Defects that break the target today

Plumbing:

1. `SQLiteSnapshot.query` reports every prepare failure as `unsupported`. `Application.routes()` then **hides the whole domain** from `tools/list` after a transient error.
2. `Database changed during copy; retry` goes to the client. Messages writes its WAL often, so this is a routine failure.
3. `BackendBridge.call` has no deadline. One hung helper hangs the tool call forever.
4. `Daemon.runDaemon` exits on any failed `accept` (including `EINTR`). All sessions drop.
5. A daemon restart kills every stdio shim. MCP clients do not restart stdio servers.
6. Without a daemon the shim falls back to in-process mode. It then runs with the client's permissions and fails differently.
7. A killed helper leaves a private database copy in the temp directory. Nothing removes it.
8. `amcpd.log` and `audit.jsonl` grow without limit.

Messages:

9. The decoder accepts one typedstream layout. Other layouts return `decode_error` and can never match a search.
10. Tapbacks, group events, edits and unsent messages look like normal or empty messages.
11. Search and thread paging use `LIMIT 200 OFFSET n`. Cost grows quadratically. There is no cursor and no date filter.
12. One message joined to several chats appears several times.
13. Dates are raw Apple nanoseconds. Old rows hold seconds.
14. No attachment metadata. No service (iMessage, SMS, RCS). No delivery state.

Notes:

15. Rows are classified by `ZTITLE1 IS NOT NULL`, not by entity. Core Data suffixes shift between macOS versions.
16. Notes in Recently Deleted are returned as live notes.
17. Output is plain text. Checklists, headings, lists, links and tables are lost.
18. No dates, no account, no snippet, no pinned flag. Results sort by row id, not by modification date.
19. Body size is unbounded. Claude Code cuts tool output at 25,000 tokens.

Reminders:

20. `reminders_search` sorts by a random UUID and then applies the limit. The result is an arbitrary subset.
21. Create and update accept only title and notes. There is no due date, priority, URL or list move.
22. Output has no ISO dates, no list title, no completion date.
23. A client retry after a timeout creates a duplicate reminder.

MCP surface:

24. Every argument is an undescribed `string`. Five tools have a generated description ("Read reminders get").
25. Errors carry no code and no fix. The model cannot self-correct.
26. No pagination on any tool.

Setup:

27. The window needs five manual steps in a fixed order: save, request, open settings, restart service, check access.
28. Status does not update after a grant until the user clicks Check Access.
29. No client connection help. No way to see what the service did.

## Decisions

Each decision states the choice, the rejected option, and the reason. All eight are accepted.

| # | Decision | Rejected | Reason |
|---|---|---|---|
| 1 | Keep private copies. Add an internal retry and a clone-first copy | Open the live database read-only | A read-only WAL reader writes read marks into the live `-shm` and holds locks that delay checkpoints. That breaks the repo rule "query private copies". The copy path already detects torn copies by fingerprint. The probe shows a copy needs no valid `-shm` |
| 2 | The stdio shim becomes the MCP server. It calls the daemon with one short connection per request and retries reads | A long-lived byte relay | Sessions survive daemon restarts and upgrades. `DaemonClient` already implements the per-call connection |
| 3 | Remove the silent in-process fallback. Wait for the daemon, then return a typed error. Keep `--in-process` | Fall back silently | The fallback runs under another TCC identity. It turns "service is starting" into "permission denied" |
| 4 | Sign with `Developer ID Application` | Keep `Apple Development` | The Developer ID requirement is bundle id + team id. It survives certificate renewal. The current requirement pins a certificate that expires yearly. Cost: one last permission reset on the switch |
| 5 | Text JSON stays the canonical tool output | `structuredContent` only | Claude Desktop did not pass `structuredContent` to the model (sweetrb/apple-notes-mcp #264) |
| 6 | Messages send ships last, off by default, with a native confirmation and a database receipt check | Trust the AppleScript result | On macOS 26, `send` can report success and deliver nothing (steipete/imsg #90) |
| 7 | No delete tools in this plan | Add `*_delete` | Not requested. `PLAN.md` keeps deletes off in v1 |
| 8 | Stay on MCP swift-sdk 0.12.1 | Hand-rolled protocol | It is the latest release. It supports spec 2025-11-25. Spec 2026-07-28 removes `initialize`. Track the SDK |

## Phases

Each phase ends in a state the tests can assert. One commit per numbered item.

### Phase 0. Zero-regret plumbing (done, 54 tests pass)

1. `Sources/AMCPCore/SQLiteSnapshot.swift`: retry the copy up to 5 times with backoff when the source changes. Report `unsupported` only for a missing table or column.
2. `Sources/AMCPServer/BackendBridge.swift`: 30 s deadline. Kill the helper and return `unavailable("... timed out")`.
3. `Sources/amcpd/Daemon.swift`: a failed `accept` skips one connection. The daemon keeps running. Remove stale `amcp-*` copies at start.
4. `Sources/AMCPIPC/AgentInstallation.swift`: add `AssociatedBundleIdentifiers` so Login Items shows AMCP, not an unnamed job.
5. `Sources/AMCPIPC/LocalSocket.swift`: listen backlog 16 becomes `SOMAXCONN`. Clients retry a refused connection for 0.5 s. Found by the new burst test: 20 quick connections filled the queue, and a busy daemon looked like a missing daemon.
6. `Sources/RemindersBackend/RemindersBackend.swift`: search sorts open first, then due date, then newest, before the limit (defect 20).

### Phase 1. Measure, then make sessions survive

1. `Sources/AMCPCore/Audit.swift`: add `duration_ms` and `error_code`. Add size-based rotation (keep 1 old file) for `audit.jsonl` and `amcpd.log`.
2. New `amcp doctor --schema`: prints table and column names plus `Z_PRIMARYKEY` entity names for all three stores. Names only. Output goes to `Fixtures/schemas/macos-<version>.json`.
3. New `amcp doctor --coverage`: counts only. Messages with decoded text / with `decode_error`. Notes decoded / unsupported. This is the live accuracy number.
4. Done. `Sources/AMCPIPC/DaemonClient.swift`: accept tool arguments and `tools/list`. Retry connect for 15 s on `ENOENT`/`ECONNREFUSED` (launchd respawn is throttled to 10 s).
5. Done. `Sources/amcp/CLI.swift`, `Sources/AMCPServer/MCPServer.swift`: implement decision 2 and 3. A read call that loses its connection is sent again once. A write call returns `outcome_unknown` and is never sent again.
6. `Sources/AMCPCore/Models.swift`: `AMCPError` gains a stable code and a `hint`. `MCPServer.swift` returns `{"error":{"code","message","hint","retryable"}}` with `isError: true`.
7. Contacts index done (two-minute lifetime). Daemon-side cache of schema checks and the Contacts index, keyed by source fingerprint. `tools/list` stops taking two snapshots per call.

Done when: killing and restarting `amcpd` during a 1,000-call loop loses zero read calls.

### Phase 2. Messages read correctness

Files: `Sources/MessagesReader/*`, `Fixtures/synthetic/generate.py`, `Tests/AMCPTests/ReaderTests.swift`.

1. Build every query from `PRAGMA table_info`. Optional columns add fields. Only the five core tables are required.
2. Replace the decoder with a tolerant typedstream reader: locate the first `NSString` or `NSMutableString` payload after `+`, with 1, 3 and 5 byte lengths. Keep the 8 MB bound. Never use `NSUnarchiver`.
3. Done; `unsent` is inferred, not read from `message_summary_info`. Classify rows. `item_type != 0` becomes `kind: "system"` with an `event`. `associated_message_type` 2000-3007 becomes a reaction on its target, not a message. `date_edited`, `date_retracted` set `edited_at`, `unsent`. `thread_originator_guid` sets `reply_to`.
4. Done, in local time. Dates become ISO 8601 UTC. Values under 10^12 are seconds.
5. Keyset pagination on `(date, ROWID)`. Add `before`, `after`, `cursor` to `messages_thread` and `messages_search`. Add `chat_id` and `contact` filters to search. De-duplicate by message row.
6. Done. Search gets a scan budget (rows and time). The result reports `scan_complete` and a `cursor` to continue.
7. `attachments` (`name`, `type`, `bytes`) done. Add `service`, `delivery` (`pending`, `sent`, `delivered`, `read`, `failed`) and `attachments` (`name`, `mime_type`, `bytes`, `kind`). No file content.
8. `is_group` done. `messages_chats`: add `service`, `is_filtered` (unknown senders, spam), `last_message_at`, `unread_only`.

Done when: `doctor --coverage` on this Mac shows at least 99.99% of text-bearing messages decoded, and each row kind has a fixture test.

### Phase 3. Notes read correctness

Files: `Sources/NotesReader/*`, fixtures, `NotesSearchTests.swift`.

1. Resolve entities through `Z_PRIMARYKEY` (`ICNote`, `ICFolder`, `ICAccount`, `ICAttachment`). Resolve suffixed columns (`ZTITLE*`, `ZACCOUNT*`, `ZCREATIONDATE*`, `ZMODIFICATIONDATE*`) from the data: the candidate that is non-null for that entity.
2. Exclude notes whose folder has `ZFOLDERTYPE = 1`. Add `include_trashed`. Report folder `kind` (`default`, `trash`, `smart`), `parent_id`, `account`.
3. `notes_search` returns `modified_at`, `created_at`, `snippet`, `pinned`, `locked`, `has_attachments`, sorted by modification date, with a cursor.
4. New `Sources/NotesReader/NoteMarkdown.swift`: render attribute runs. Title, heading, subheading, monospaced block, bullet, dash, numbered list, checklist with done state, indent, bold, italic, strikethrough, link, block quote.
5. Attachments render as `[attachment: <type> "<name>"]`. Hashtags, mentions and inline links use `ZALTTEXT`.
6. Tables: decode `ZMERGEABLEDATA1` into a Markdown table. Separate commit. On failure render `[table]` and set `lossy`.
7. `notes_get` takes `offset` and `max_chars` (default 40,000). The result reports `truncated` and `next_offset`. It returns the stable `ZIDENTIFIER` next to the row id.

Done when: `lossy` is false for notes built only from the styles in item 4, and `doctor --coverage` shows zero unsupported bodies on this Mac.

### Phase 4. Reminders read and write

Files: `Sources/RemindersBackend/*`, `ReminderWriterTests.swift`.

1. Search: `completed` defaults to `false` and uses `predicateForIncompleteReminders`. Add `due_before`, `due_after`. Sort by due date, then creation date. Add a cursor.
2. Output: ISO `due` plus `due_all_day`, `created_at`, `modified_at`, `completed_at`, `list_title`, `url`, `has_alarm`, `recurrence` (readable text).
3. `ReminderDraft` and both write tools gain `due` (ISO date or date-time, `null` clears), `priority` (`none`, `low`, `medium`, `high`), `url`, and `list_id` on update (move).
4. A date without a time writes date-only components (all-day). A date-time writes the local time zone and adds an alarm at the due time, as the Reminders app does.
5. Writes take an optional `request_id`. The daemon keeps results for 10 minutes and returns the first result for a repeated id.
6. Every write is read back from EventKit before it returns. The response is the stored state.
7. Not in EventKit: flagged, tags, subtasks, sections. A read-only SQLite fallback is possible later. Not in this plan.

### Phase 5. Tool surface

Files: `Sources/AMCPCore/Policy.swift` (`Route`), `Sources/AMCPServer/MCPServer.swift`, `docs/tools.yaml`.

1. `Route` arguments become typed specs: name, type, description, enum, format, default. Validation and the JSON schema come from the same spec.
2. Every tool gets a hand-written description: what it returns, the id it needs, and which tool supplies that id.
3. Annotations: `title`, `readOnlyHint`, `destructiveHint: false`, `idempotentHint`.
4. One response envelope: `data`, `next_cursor`, `truncated`, `untrusted_content`. Cap every response at 80,000 characters.
5. Server `instructions` explain the id flow and the untrusted-content rule.
6. Send `notifications/tools/list_changed` when the policy file changes.

### Phase 6. Welcome and settings

Files: `Sources/AMCPOnboarding/*`, `SetupTests.swift`. No backend change.

Principles: no Save button, no manual restart, no step order to remember, plain words.

1. **Autosave.** A toggle writes the policy at once. The daemon already reloads the policy per call. Remove "Save Selections" and every "save first" gate.
2. **Live status.** Poll every 2 s while the window is visible, and on app activation. A grant flips the badge to Ready without a click.
3. **Self-healing service.** Done in part: setup starts a stopped service when it opens, and Ready needs a running service. Open: start the service when it is not running at any time. Restart it once when the app can read a store and the daemon cannot. Move "Restart" to Advanced.
4. **Welcome flow** on first run, three steps with a progress header:
   - Choose apps: one card per app with icon, switch, and for Reminders an access picker (Read, Read and change).
   - Allow access: one row per needed permission with a live check mark. Full Disk Access shows numbered steps, a draggable AMCP icon, and Open Settings.
   - Connect: a client picker (Claude Code, Claude Desktop, Cursor, Codex) with a Copy button, then a Test button that shows counts only.
5. **Settings window** after the first run, four tabs:
   - Apps: the same cards with a status badge and one fix button per problem.
   - Clients: the connection snippets.
   - Activity: the last 100 audit records (time, tool, result, duration). No content.
   - Advanced: service state, Restart, Reveal in Finder, Copy Diagnostics.
6. Every error names the cause and has one button that fixes it. Remove "Copy Daemon Path" from the main view.
7. The app never edits a client configuration file. It only copies text (iMCP #47 erased a user's config).
8. Try the new Settings deep link first, then the old one, then open System Settings.
9. App icon and About panel version. Done ahead of the rest: no Dock icon, menu bar item, Start at login, Quit AMCP (see `LIFECYCLE.md`).
10. VoiceOver labels, full keyboard access, light and dark appearance. Manual check on both Macs.

### Phase 7. Notes write (needs Automation consent)

1. New helper `amcp-actor-helper` and `Sources/ScriptActor`. Fixed AppleScript templates, parameters passed as arguments. 20 s deadline. Add `NSAppleEventsUsageDescription`.
2. Setup gets an "Allow AMCP to control Notes" row. The status check uses `AEDeterminePermissionToAutomateTarget` without a prompt.
3. `notes_create(title, markdown, folder_id?)`: Markdown to the HTML subset that Notes keeps. Verify by reading the new row from a snapshot.
4. `notes_append(id, markdown)`: refuse when the note has attachments, checklists or tables, because `set body` destroys them. Return a typed error that says why.
5. Policy: `notes: write`. Off by default.

### Phase 8. Messages send (done, see `DESIGN.md`)

1. `messages_send(chat_id | to, text, service?)`. Policy `messages: write`, off by default.
2. `amcpd --confirm-send` shows a native confirmation with recipient and full text. The model cannot answer it. `confirmSend: false` skips it.
3. The daemon runs `/usr/bin/osascript` with a fixed template. No separate actor helper: osascript is the process that sends events, and it reads no database.
4. The reader polls a snapshot up to 8 s for the outgoing row. Status is `delivered`, `sent`, `pending`, `failed` or `outcome_unknown`. Never retried.
5. Left out: recipient allowlist and rate limit. The dialog covers both. Add them when a real case shows up.
6. Open: one live send on each Mac, by you, to confirm the Automation prompt and the group path.

## Verification track

Runs in every phase. This is what proves the target.

| Check | What it proves | Where |
|---|---|---|
| Soak: 10,000 reads while a writer commits to the synthetic WAL database | Snapshot retry, no torn reads. Pass: at most 1 failure | `Tests/AMCPTests/SoakTests.swift`, opt-in by environment variable |
| Chaos: restart the daemon and kill helpers during a call loop | Sessions survive, no hang | same file |
| Fuzz: 100,000 mutated typedstream, gzip and protobuf inputs | No crash, bounded memory | `ReaderTests.swift` |
| Schema fixtures per macOS version from `doctor --schema` | Column drift is caught before users see it | `Fixtures/schemas/` |
| `doctor --coverage` on both Macs | Real decode rate, counts only | manual, recorded in `DESIGN.md` |
| `docs/tools.yaml` snapshot | Tool contract changes are reviewed | existing test |
| Release checklist: clean user, install, grant, upgrade, grants kept | Permission retention | `docs/SETUP.md` |

## Risks and unknowns

- Reminders and Notes column names come from third-party reverse engineering. `doctor --schema` on this Mac must confirm them before phase 3.
- Apple announced tighter Full Disk Access controls on 2026-10-02, with no version named. The onboarding text may need to change.
- The Settings deep link is not verified on macOS 14, 15, 26 and 27. Item 6.8 handles both forms.
- Whether a Full Disk Access grant reaches a running daemon without a restart is not settled. Item 6.3 restarts once.
- An Automation prompt for a background agent is not verified. Phase 7 triggers it from the setup window, which has the same signature.
- The live 2 s latency is not explained yet. Phase 1 item 1 measures it.

## Sources

- Messages: ReagentX/imessage-exporter (`docs/tables`, `message.rs`, `dates.rs`), steipete/imsg (`TypedStreamParser.swift`, `docs/send.md`, issues #90 #107 #233 #263 #340 #346 #372)
- Notes: threeplanetssoftware/apple_cloud_notes_parser (`notestore.proto`, `AppleNoteStore.rb`, `AppleNotesEmbeddedTable.rb`), obsidianmd/obsidian-importer, sweetrb/apple-notes-mcp (README, issues #162 #189 #207 #237 #264 #321)
- Reminders: Apple EventKit documentation, mattheworiordan/remi `APPLE_REMINDERS_INTERNALS.md`, FradSer/mcp-server-apple-events #113 #149, mattt/iMCP #44 #315
- TCC and signing: Apple TN3127, Apple Developer Forums threads 756510 and 678819, `man launchd.plist`
- SQLite: sqlite.org `howtocorrupt.html`, `wal.html`, `uri.html`
- MCP: specification 2025-11-25 and 2026-07-28 changelog, modelcontextprotocol/swift-sdk releases, code.claude.com/docs/en/mcp
- Local: `sdef` of Notes and Messages on macOS 27.0.1, the probes in the Measured table
