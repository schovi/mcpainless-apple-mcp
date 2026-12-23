# AMCP

**Let your AI assistant use the Apple apps on your Mac: Reminders, Calendar, Notes, Messages and Contacts.**

Ask Claude, Cursor or another AI app things like:

- "What is on my calendar this week, and which reminders are overdue?"
- "Find my note about the apartment and turn the open checklist items into reminders."
- "Summarize my unread messages."
- "What did Anna write about the trip last week?"
- "Tell Anna that dinner at 7 works for me."

You decide which apps it can see, and what it may change:

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-dark.png">
    <img src="docs/images/settings-light.png" width="560" alt="AMCP settings window. Each of the five apps has a checkbox, a switch that allows changes, and its macOS permission.">
  </picture>
</p>

## How it works

```
Your AI app  ⇄  AMCP  ⇄  Reminders, Calendar, Notes, Messages, Contacts
```

AMCP is a small Mac app with a background service. It speaks [MCP](https://modelcontextprotocol.io), the open protocol that AI apps use to call outside tools. When you ask about your calendar, the AI app calls an AMCP tool, and AMCP reads the calendar on your Mac and returns the answer.

- **You choose.** Each app is off, read, or read and write. Every app starts as read, but AMCP sees nothing until you also grant the macOS permission.
- **It runs on your Mac.** AMCP makes no network requests. It has no account and no telemetry.
- **Its permissions are its own.** You give access to AMCP, not to your terminal or your AI app.

**What leaves your Mac?** Your AI app receives what the tools return, and sends it to the model it uses. If that model runs in the cloud, so does this data. Switch off every app you do not want it to see.

## You confirm every message

Sending is off until you allow it. After that, AMCP shows you the recipient and the full text each time. By default, nothing leaves until you click **Send**.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/send-dialog-dark.png">
    <img src="docs/images/send-dialog-light.png" width="400" alt="Dialog with the question Send this message, the recipient, the full text, and the buttons Do not Send and Send.">
  </picture>
</p>

## Install

You need macOS 14 or later, and Xcode with Swift 6.1 or later. You build AMCP yourself; there is no download yet.

```sh
git clone https://github.com/schovi/amcp.git
cd amcp
make reinstall
open /Applications/AMCP.app
```

In the AMCP window:

1. Choose the apps and click **Save Selections**.
2. Click **Request Access…** for Reminders, Calendar and Contacts.
3. For Notes and Messages, add AMCP.app in System Settings → Privacy & Security → Full Disk Access. AMCP reads their databases, and macOS protects those with this permission.
4. Click **Start or Restart Service**, then **Check Access**.

Without a signing certificate, macOS forgets these permissions at each reinstall. See [signing](docs/SIGNING.md).

[The settings guide](docs/SETUP.md) explains every switch, the command line and how to uninstall.

## Connect your AI app

Scroll down in the AMCP window and copy the configuration:

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/connect-dark.png">
    <img src="docs/images/connect-light.png" width="560" alt="Lower part of the settings window, with buttons that copy the Claude Code command and the JSON configuration, the login and menu bar switches, and the service status.">
  </picture>
</p>

**Claude Code:** run the command.

```sh
claude mcp add --scope user amcp -- /Applications/AMCP.app/Contents/MacOS/amcp serve --stdio
```

**Claude Desktop, Cursor and other apps** with an `mcpServers` file: add the JSON.

```json
{
  "mcpServers": {
    "amcp": {
      "command": "/Applications/AMCP.app/Contents/MacOS/amcp",
      "args": ["serve", "--stdio"]
    }
  }
}
```

Restart the AI app, then ask it: "What is on my calendar today?"

## What it can do

| App | Your AI can read | Your AI can change, if you allow it |
|---|---|---|
| Reminders | Lists and reminders, by text, list or due date | Create, edit and complete reminders |
| Calendar | Calendars and events, repeating ones too | Add events |
| Notes | Folders and notes, with search | Nothing |
| Messages | Chats, unread messages and search | Send a message |
| Contacts | Names, phone numbers and email addresses | Nothing |

- Notes come back as Markdown with headings, lists, checklists and links.
- Search ignores case and accents.
- Contact names appear in Messages results when Contacts is on.
- There is no delete tool, and `calendar_create` cannot invite people.

<details>
<summary>Tool names</summary>

| App | Read | Write, off by default |
|---|---|---|
| Reminders | `reminders_lists`, `reminders_search`, `reminders_get` | `reminders_create`, `reminders_update`, `reminders_complete` |
| Calendar | `calendar_list`, `calendar_events` | `calendar_create` |
| Notes | `notes_folders`, `notes_search`, `notes_get` | |
| Messages | `messages_chats`, `messages_thread`, `messages_search` | `messages_send` |
| Contacts | `contacts_search` | |
| AMCP | `amcp_status` | |

Every parameter is in [docs/tools.yaml](docs/tools.yaml).

</details>

## Before you allow writes

A note, message or event can contain text that tries to give your AI instructions. AMCP marks Apple content as untrusted, but the model decides what to do with it.

- **Keep "Ask before every message" on.** With that switch off, a message leaves as soon as the AI app asks. Text in a message that you received could then make the AI send your private data to someone. Switch it off only on a Mac with no person at the screen, and only if you accept that risk.
- **Reminders and events have no dialog.** Once you allow changes there, AMCP makes them at once.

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

- **It is young.** Tests use synthetic data. Development runs on macOS 27; macOS 14, 15 and 26 need reports from people who use them.
- AMCP reads what is on this Mac. Messages or notes that exist only in iCloud do not appear.
- Tables, drawings and files in notes are placeholders. Message attachments are listed, not opened.

## Develop

Bug reports and pull requests are welcome.

```sh
make build
make test
make screenshots   # redraws the images above with made-up data
```

Tests never touch real Apple data and never send a message. Start with [the design](docs/DESIGN.md) and [the working rules](AGENTS.md).

## License

[Apache-2.0](LICENSE). AMCP is not affiliated with Apple.
