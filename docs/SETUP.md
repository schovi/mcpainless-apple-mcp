# Settings

Open AMCP from Applications. It has no Dock icon; opening it again shows the window.

## Apps

Each app has a card with its switch, its options and its macOS permission. Click **Save Selections** to apply a change.

- An app that is off disappears from the client's tool list.
- **Allow changes to Reminders** adds the create, update and complete tools.
- **Allow adding events** adds `calendar_create`.
- **Allow sending messages** adds `messages_send`. Click **Request Access…** next to Control of Messages; macOS asks once, and that request sends nothing.
- Switching an app off and on again selects read, never write.

Reminders, Calendar and Contacts ask for their permission with **Request Access…**. After a denial, use **Open Settings…**.

## Full Disk Access

Notes and Messages share this permission. AMCP cannot request it:

1. Click **Open Settings…** in the Notes or Messages card.
2. Drag AMCP.app from the card into the list, or click **Show AMCP in Finder** and add it.
3. Switch it on, restart the service and click **Check Access**.

If macOS wants an executable, **Setup → Copy Daemon Path** in the menu gives the path.

## Sending without a person at the Mac

Every send waits for a click, so on an unattended Mac every send is declined.
Switch off **Ask before every message**, or run `amcp config send-confirmation off`. Read the [risk](SECURITY.md#what-remains) first.

## General

These switches apply at once.

- **Start at login.** Off: the service starts when you open AMCP.
- **Show in menu bar.** Off: closing the window ends the app, and the service keeps running.
- **Quit AMCP** stops the service too. Clients get an error until you open AMCP again.

## Command line

`/Applications/AMCP.app/Contents/MacOS/amcp` does the same without the window:

```sh
amcp config                       # show the policy
amcp config calendar write        # off, read or write
amcp doctor                       # access per app
amcp live-smoke                   # row counts only, never content
amcp uninstall-agent              # remove the service
```

## Uninstall

```sh
make stop
rm -r /Applications/AMCP.app "$HOME/Library/Application Support/amcp"
tccutil reset All cz.schovi.amcp
```
