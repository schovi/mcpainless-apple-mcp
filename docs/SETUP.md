# AMCP setup

Run on the Mac that holds your Apple data:

```sh
swift build
.build/debug/amcp setup
```

Running `amcp` without arguments opens the same window.
`amcp serve --stdio` keeps the MCP transport headless and never opens onboarding or consent dialogs.
On workhorse, view its desktop through Screen Sharing before starting setup.

## Choose only the apps you need

1. Select Reminders, Notes, Messages or Contacts. Every app is optional.
2. Click **Save Selections**. Disabled domains disappear from the MCP tool list.
3. Each app has its own card with its switch, options and macOS permission. Use **Request Access…** or **Open Settings…** in that card.
4. The service starts when the window opens. Click **Check Access** after you change a macOS permission.
5. Close or quit setup when finished. The background service keeps running.

Reminders changes stay disabled unless you enable **Allow changes to Reminders** and save.
macOS's Reminders permission covers reads and writes, while AMCP policy limits exposed tools.
Turning Reminders off and back on selects read mode, without restoring write mode.
No setup operation creates, edits or deletes Apple data.

Notes and Messages share the same OS permission, but AMCP exposes them independently.
With both disabled, setup says Full Disk Access is not needed and hides its permission actions.
All three domains can be disabled; AMCP then exposes only its system tools.
Saving selections, checking status and starting the service never request consent.
Only clicking **Request Access…** invokes the Reminders consent API.
If macOS already denied access, use **Open Settings…** in the Reminders card to change that choice.

## General settings

AMCP has no Dock icon. Open it from Applications; opening it again shows the window.

- **Start at login.** On: the service starts when you log in. Off: it starts when you open AMCP.
- **Show in menu bar.** Adds a menu bar item with the service state, Settings and Quit. Off: closing the window ends the app process, and the service keeps running.
- **Quit AMCP.** Stops the service and the app. MCP clients get an error until you open AMCP again.

These switches apply at once. They do not need **Save Selections**.

## Sending messages

Enable **Allow sending messages** in the Messages card, save, then click **Request Access…** next to Control of Messages.
macOS asks once to let AMCP control Messages. That request sends no message.
Every later send shows a dialog with the recipient and the full text. Nothing leaves until you click **Send**.
Return does not confirm. The dialog expires after 45 seconds and then counts as declined.

On a Mac with no person at the screen nobody can click **Send**, so every send is declined.
For that Mac, switch off **Ask before every message** and save, or run `amcp config send-confirmation off`.
Every message then leaves as soon as the MCP client sends it. Leave the switch on for a Mac that you sit at.
If macOS shows no prompt, use **Open Settings…** in the same row and enable Messages under AMCP.

## Full Disk Access

AMCP cannot grant Full Disk Access itself.
**Open Settings…** in the Notes or Messages card attempts to open its privacy pane, with System Settings as a fallback.
The window also gives the manual route: Privacy & Security → Full Disk Access.
Click **Show AMCP in Finder**, then add or drag `AMCP.app` into the list and enable it.
If macOS requires an executable, **Setup → Copy Daemon Path** in the menu bar supplies the precise bundled daemon path.
Restart the service and check status after granting access.
Unavailable data or an unsupported schema can still prevent a read after a grant.

The Reminders consent API and usage-description requirement come from
[Apple's EventKit documentation](https://developer.apple.com/documentation/eventkit/ekeventstore/requestfullaccesstoreminders(completion:)) and
[the privacy key reference](https://developer.apple.com/documentation/bundleresources/information-property-list/nsremindersfullaccessusagedescription).
[Apple requires the person using the Mac to grant Full Disk Access in System Settings](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox).
Privacy-pane deep links are best effort; their exact behavior needs a manual check on each supported macOS release.

## App and service identity

Setup prepares `~/Library/Application Support/amcp/AMCP.app` from the five installed companion executables.
The app includes `NSRemindersFullAccessUsageDescription` and `NSContactsUsageDescription` and uses `amcpd` as its main executable.
The same bundled executable runs the setup window and the LaunchAgent, in separate processes.
The app opens setup by default; the agent passes `--daemon` to keep its process headless.
The setup button replaces AMCP's existing agent configuration with this bundled daemon path.
Restarting disconnects active MCP sessions. A failed update attempts to restore the previous service.
If replacement fails, the error points to a private `agent-previous.plist` backup for recovery.

Nothing signs or notarizes the bundle. Its permissions are not guaranteed to survive a rebuild or upgrade.
The prior TCC spike covers the earlier unbundled executable topology, not a successful grant to this app.
Sharing executable bytes and a path reduces identity differences; it does not prove how macOS attributes a grant.
A manual grant-and-read check remains required before claiming working onboarding or independent helper permissions.

To prepare files without opening a window:

```sh
.build/debug/amcp setup --prepare
```

Preparation does not change policy, register the service or request permissions.
An unchanged bundle retains its files. Changed binaries replace only AMCP's managed bundle.
Quit setup before rerunning it after an upgrade so it can refresh those binaries.
The app is self-contained; its copied binaries remain after a Homebrew uninstall.
Remove the agent first with `amcp uninstall-agent` if you no longer want it running.
Policy, audit logs, the prepared app and existing TCC grants remain until you remove them separately.

## Verification limits

Unit tests use temporary policy files and mocked consent/service actions.
Bundle tests check metadata, companion files, unchanged identity, updates and refusal to replace an unmanaged app.
A prepared real app's daemon passed a synthetic schema/count smoke with Reminders disabled.
Debug and release builds pass. No real consent dialog or grant ran during implementation.
The window, light/dark appearance, keyboard navigation, VoiceOver and grant inheritance need an interactive check on workhorse.
