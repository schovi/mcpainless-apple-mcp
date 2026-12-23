# Design

## Processes

```
MCP client
  └─ amcp serve --stdio        holds the MCP session, reads no Apple data
       └─ Unix socket
            └─ amcpd           LaunchAgent: policy, routing, contact names, audit
                 ├─ amcp-reader-helper      Notes and Messages, from database copies
                 ├─ amcp-reminders-helper   EventKit
                 ├─ amcp-calendar-helper    EventKit
                 ├─ amcp-contacts-helper    Contacts
                 └─ amcpd --confirm-send    the send dialog
```

**Why a service.** macOS assigns the access of a command-line tool to the app that started it. Without the service, your terminal or MCP client would need Full Disk Access.
A helper that the service starts counts as the service. The helpers separate code, not permissions.

**Why one connection per request.** A restart or an update of the service never ends the client's session.
The shim waits up to 10 seconds for a starting service. It repeats a read whose connection dropped once, and never repeats a write.

[LIFECYCLE.md](LIFECYCLE.md) says what runs when, and what a reinstall does.

## Modules

| Module | Content |
|---|---|
| `AMCPCore` | Policy, the tool table (`Router`), parameter types, dates, audit log, database copies |
| `AMCPServer` | MCP server, tool descriptions, dispatch, contact names, sending |
| `AMCPIPC` | Socket, LaunchAgent, app bundle |
| `AMCPOnboarding` | Settings window, menu bar item, send dialog |
| `RemindersBackend`, `CalendarBackend`, `ContactsBackend` | Apple frameworks |
| `NotesReader`, `MessagesReader` | Database readers and body decoders |

To add a tool: add a `Route`, describe it in `ToolDescriptions`, implement it in the backend. A test fails when a description is missing. `swift test` refreshes `tools.yaml`.

## Reading databases

- AMCP copies the database with its `-wal` and `-shm` files and opens only the copy. On APFS the copy is a clone, so its size does not matter.
- A copy that overlaps a write is taken again, up to five times.
- The readers check for the columns they need, not for a macOS version. Columns that not every version has are optional. An unknown schema hides the app's tools.
- There is no full integrity check. It read the whole library on every call, and SQLite already reports damage in the pages it reads.

Measured on a synthetic library of 500,000 messages and 1 GB: list chats 0.6 s, read a chat 0.1 s, find a common word 0.3 s, search every message for a text that does not exist 5 s.

### Messages

- The text is in `text`, or in `attributedBody` as a typedstream archive. The decoder reads only its leading string.
- Messages come in date order. Row ids follow the order in which this Mac received them, which differs after an iCloud sync. `next_cursor` continues when more is left; a search also stops after 20 seconds.
- `kind` is one of `message`, `reaction`, `reaction_removed`, `system`, `app`, `attachment`, `unsent`. `unsent` is inferred from an edit date with no text left.
- `chat_message_join.message_date` and the index on unread rows make the chat list independent of the library size.

### Notes

- A body is a gzip-compressed protobuf: field 2 → 3 is the note, 2 its text, 5 its formatting runs. A run has its length in UTF-16 units (1), paragraph style (2), font weight (5), strikethrough (7), link (9) and attachment (12).
- The field numbers follow the [Notes parser schema](https://github.com/threeplanetssoftware/apple_cloud_notes_parser/blob/master/proto/notestore.proto). The code is written independently.
- Recently Deleted is a folder of its own. Its notes stay hidden.
- Tables are stored as a separate merge format, which AMCP does not read.

## Sending

1. The reader resolves the recipient and notes the highest message row.
2. The dialog asks the person, unless the policy says otherwise.
3. `osascript` runs a fixed script.
4. The reader looks for a new outgoing row with the same text for up to 8 seconds and reports its status. No row gives `outcome_unknown`.

A one-person chat is addressed by its handle: on macOS 26 a send to such a chat id can report success and deliver nothing.

## Not verified on real data

Calendar, reminder due dates, note formatting and the send script have tests with synthetic data only. Group sends by chat id are also unverified.
