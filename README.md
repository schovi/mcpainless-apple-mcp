# amcp

Local MCP bridge for macOS 14+, built with Swift 6.1+ and the official MCP Swift SDK.
Apache-2.0. The unsigned development build uses a LaunchAgent and domain-specific subprocess helpers.

```sh
swift build
swift test
.build/debug/amcp setup
.build/debug/amcp serve --stdio
```

To reinstall into `/Applications`:

```sh
make reinstall
open /Applications/AMCP.app
```

`reinstall` builds a release, stops AMCP, replaces `/Applications/AMCP.app`, then starts the service again.
It retains policy and audit logs. Opening the app also starts a stopped service.
A service or setup window that is still running when its executable is replaced restarts itself from the new build.
The installer does not open GUI or consent dialogs. `/Applications` must be writable by your user.

`amcp setup` opens a native window to select domains, save policy, request Reminders access and open privacy settings.
Running `amcp` without arguments opens the same window. Every domain is optional.
Setup starts the service from its own app bundle when the window opens. **Start or Restart Service** restarts it by hand.
See [setup instructions](docs/SETUP.md), including preparation without opening a window.
AMCP has no Dock icon. Its window has switches for **Start at login** and **Show in menu bar**, and **Quit AMCP** stops the service too.
See [lifecycle](docs/LIFECYCLE.md) for what runs when, and what a reinstall does.

`serve --stdio` holds the MCP session and sends each request to the daemon over its private Unix socket, one short connection per request.
A daemon restart or upgrade does not end the session. Without a daemon, a tool call returns an error that says to open AMCP.app.
It never reads Apple data itself. `serve --stdio --in-process` explicitly selects in-process mode, with the client's own permissions.
`uninstall-agent` unloads the service and removes its plist; it retains audit and policy files.

Default policy exposes 11 read tools for Reminders, Notes, Messages and status.
Reminders uses EventKit. Notes and Messages read temporary SQLite copies with WAL/SHM sidecars.
Notes searches titles and decoded bodies; Markdown output remains lossy plain text.
Messages decodes supported attributedBody text. Unsupported formats are reported.

```sh
.build/debug/amcp doctor
.build/debug/amcp doctor --mcp-config claude
.build/debug/amcp config
.build/debug/amcp config messages off
.build/debug/amcp config reminders write
```

Reminders write mode adds create, update and complete. Notes remains read-only.
Messages write mode adds `messages_send`. A dialog on the Mac shows the recipient and text, and nothing leaves until you click Send.
No delete or HTTP tool exists. `make reinstall` signs with your Developer ID; see [signing](docs/SIGNING.md).
Only the setup window's explicit Reminders button requests consent. MCP tools and diagnostics never prompt.
Full Disk Access still requires your action in System Settings.
The [executed TCC spike](docs/TCC_SPIKE.md) found daemon responsibility for helper access, without independent helper permission identities.
Earlier live domain probes on workhorse required permissions. The new bundled consent flow still needs a manual grant-and-read check.

Policy and redacted `audit.jsonl` live in `~/Library/Application Support/amcp`.
Malformed policy fails closed. Policy changes apply to listing and subsequent calls without restart.
`install-agent` writes `~/Library/LaunchAgents/cz.schovi.amcp.plist` with the current executable paths.
Reinstall the agent after moving the binaries. `doctor` uses the daemon when available.
`doctor --in-process` and `doctor --helpers` inspect alternative launch contexts without prompting.

```sh
scripts/live-smoke.sh
```

Live smoke runs only `reminders_lists`, `notes_folders` and `messages_chats`.
It prints schema/access status and returned row counts, never Apple content or identifiers.
Counts describe bounded results, not whole-library totals.

For isolated development, `AMCP_DATA_DIR` selects the policy/audit directory.
`AMCP_SOCKET_PATH` overrides the Unix socket path, which must fit macOS's 103-byte path limit.
`AMCP_MESSAGES_DB` and `AMCP_NOTES_DB` select source databases; readers still copy them before opening SQLite.
Agent installation preserves these selected environment settings in its plist.
The client does not send source paths or environment variables to the daemon.

```sh
python3 Fixtures/synthetic/generate.py
scripts/smoke.sh
AMCP_MESSAGES_DB="$PWD/Fixtures/synthetic/chat.db" \
AMCP_NOTES_DB="$PWD/Fixtures/synthetic/NoteStore.sqlite" \
  .build/debug/amcp doctor --helpers
```

Tests use synthetic databases. Reminders write tests use an in-memory store only.
Daemon integration tests disable Reminders. Verification never modifies live Apple data.

[Local Homebrew packaging](packaging/homebrew/README.md) builds a committed tarball into four companion executables.
A source install, formula test and uninstall passed on this Mac. No package is published.

See [implementation and limits](docs/DESIGN.md), [TCC experiment](docs/TCC_SPIKE.md),
[security boundaries](docs/SECURITY.md), [threat model](docs/THREAT_MODEL.md), and the source [plan](docs/PLAN.md).
