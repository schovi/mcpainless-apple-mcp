# AMCP

A local MCP server for the Apple apps on your Mac: Reminders, Calendar, Notes, Messages and Contacts.

- **Local.** AMCP makes no network requests. It has no account, no telemetry and no cloud part.
- **Read-only by default.** You switch each app off, to read, or to write in a settings window.
- **Its own permissions.** macOS grants access to AMCP.app, not to your terminal or your MCP client.
- **You confirm messages.** A dialog shows the recipient and the full text before a message leaves.

Your MCP client still sees what the tools return, and sends it to the model you use. Expose only the apps you want it to see.

## Install

You need macOS 14 or later and Xcode with Swift 6.1 or later. There is no binary download yet.

```sh
git clone https://github.com/schovi/amcp.git
cd amcp
make reinstall
open /Applications/AMCP.app
```

In the AMCP window:

1. Choose the apps and click **Save Selections**.
2. Click **Request Access…** for Reminders, Calendar and Contacts.
3. For Notes and Messages, add AMCP.app in System Settings → Privacy & Security → Full Disk Access.
4. Click **Start or Restart Service**, then **Check Access**.

Without a signing certificate, macOS forgets these permissions at each reinstall. See [signing](docs/SIGNING.md).

## Connect a client

**Claude Code**

```sh
claude mcp add --scope user amcp -- /Applications/AMCP.app/Contents/MacOS/amcp serve --stdio
```

**Claude Desktop, Cursor and other clients** with an `mcpServers` file:

```json
{
  "mcpServers": {
    "amcp": { "command": "/Applications/AMCP.app/Contents/MacOS/amcp", "args": ["serve", "--stdio"] }
  }
}
```

The AMCP window has copy buttons for both.

## Tools

| App | Read | Write, off by default |
|---|---|---|
| Reminders | `reminders_lists`, `reminders_search`, `reminders_get` | `reminders_create`, `reminders_update`, `reminders_complete` |
| Calendar | `calendar_list`, `calendar_events` | `calendar_create` |
| Notes | `notes_folders`, `notes_search`, `notes_get` | |
| Messages | `messages_chats`, `messages_thread`, `messages_search` | `messages_send` |
| Contacts | `contacts_search` | |
| AMCP | `amcp_status` | |

- Notes come back as Markdown with headings, lists, checklists and links.
- Search ignores case and accents.
- Contact names appear in Messages results when Contacts is on.
- No tool deletes anything, and `calendar_create` cannot invite people.
- Every parameter is in [docs/tools.yaml](docs/tools.yaml).

## Before you allow writes

A note, message or event can contain text that tries to give your model instructions. AMCP marks Apple content as untrusted, but the model decides what to do with it.

**Keep "Ask before every message" on.** With that switch off, a message leaves as soon as the client asks. Text in a message that you received could then make the model send your private data to someone. Switch it off only on a Mac with no person at the screen, and only if you accept that risk.

[SECURITY.md](docs/SECURITY.md) lists every boundary and its limits.

## When something does not work

```sh
/Applications/AMCP.app/Contents/MacOS/amcp doctor
```

| `doctor` says | Do this |
|---|---|
| `missing permission` | Open AMCP.app and click **Request Access…** for that app |
| `denied` | Switch AMCP on in System Settings → Privacy & Security |
| `Database missing or inaccessible` | Add AMCP.app to Full Disk Access, then restart the service |
| `Unsupported schema` | Your macOS version stores this app's data differently. Please open an issue with the version |
| The service is not running | Open AMCP.app |

## Limits

- AMCP reads what is on this Mac. Messages or notes that exist only in iCloud do not appear.
- Tables, drawings and files in notes are placeholders. Message attachments are listed, not opened.
- Tests use synthetic data. Development runs on macOS 27; macOS 14, 15 and 26 need reports from people who use them.

## Develop

```sh
make build
make test
```

Tests never touch real Apple data and never send a message. Start with [the design](docs/DESIGN.md) and [the working rules](AGENTS.md).

## License

[Apache-2.0](LICENSE). AMCP is not affiliated with Apple.
