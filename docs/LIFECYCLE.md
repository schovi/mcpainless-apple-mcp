# Lifecycle: what runs, when, and what a reinstall does

## Processes

All come from `/Applications/AMCP.app/Contents/MacOS`.

| Process | Command | Started by | Ends when |
|---|---|---|---|
| Service | `amcpd --daemon` | launchd, label `cz.schovi.amcp` | Logout, **Quit AMCP**, `make stop`. launchd restarts it after a crash or an update |
| App | `amcpd` or `amcpd --menubar` | You, or the service at its start | **Quit AMCP**. Also on window close when the menu bar item is off |
| Shim | `amcp serve --stdio` | The MCP client | The client ends the session |
| Helper | `amcp-reader-helper`, `amcp-reminders-helper`, `amcp-contacts-helper` | The service, one per call | The call ends. Killed after 30 s |
| Send dialog | `amcpd --confirm-send` | The service, one per send | A click, or 45 s |

Only the service and its helpers read Apple data. macOS checks their permissions as `AMCP.app`.
The shim reads nothing. It holds the client's MCP session and opens one short connection to the service per request.

## Files

| Path | Purpose |
|---|---|
| `~/Library/LaunchAgents/cz.schovi.amcp.plist` | Service registration when **Start at login** is on. launchd loads it at every login |
| `~/Library/Application Support/amcp/cz.schovi.amcp.plist` | Service registration when **Start at login** is off. It lasts until logout |
| `~/Library/Application Support/amcp/policy.json` | Which apps are exposed, and write modes |
| `~/Library/Application Support/amcp/settings.json` | Start at login, Show in menu bar |
| `~/Library/Application Support/amcp/amcpd.sock` | Socket between shim and service |
| `~/Library/Application Support/amcp/audit.jsonl`, `amcpd.log` | Audit records, service log |

## Events

| Event | What happens |
|---|---|
| Login, Start at login on | launchd starts the service. With Show in menu bar on, the service opens the app in the background with only the menu bar item |
| Login, Start at login off | Nothing runs until you open AMCP |
| Open AMCP | The window appears. There is no Dock icon. A stopped service starts. If the app already runs, the same process shows its window |
| Close the window | The service keeps running. The app process stays for the menu bar item, or ends when that item is off |
| Quit AMCP (window button, menu bar item, Cmd+Q) | The service stops for this login session, then the app exits. The registration stays, so the next login starts it again when Start at login is on |
| Switch Start at login | The registration moves between the two paths above and the service restarts |
| Client calls a tool | Shim → socket → service → helper → result |
| Service is down | The shim waits up to 10 s, then returns "The AMCP background service is not running". The session stays alive and works again once the service is back |
| Service crashes | launchd restarts it. launchd waits up to 10 s between restarts |

## Reinstall

`make reinstall` runs four steps:

1. **Build.** `swift build -c release`. The installed app keeps running.
2. **Stop.** `launchctl bootout` ends the service. The script removes the LaunchAgents registration and ends the app and helper processes. It leaves the shims alone.
3. **Install.** The script builds the bundle in a temporary folder, copies it next to the target, signs it with Developer ID and verifies it. Then it renames the old bundle away, renames the new one to `AMCP.app`, and deletes the old one.
4. **Start.** `amcp install-agent` registers the service by the Start at login setting and waits for its socket. The service opens the menu bar item when that setting is on.

AMCP is down for about 2 seconds, between step 2 and step 4.

What survives a reinstall:

- Policy, settings and the audit log.
- macOS permissions. The Developer ID signature requirement does not change between builds. See `SIGNING.md`.
- Client sessions. The running shims reconnect to the new service on their next request. A client loads the new shim build when it restarts its MCP server.

## Why a running process must never outlive its executable

macOS identifies a process by its executable file on disk. An install deletes the old file.
A process that still runs from the deleted file fails every permission check: Reminders and Contacts report denied or not granted, and Full Disk Access fails.
The system log shows `proc_pidpath_audittoken() failed` and `Failed to create Attribution Chain`.

Two guards prevent that state:

- `make reinstall` stops every such process before the swap.
- The service and the app compare their executable with the one they started from, every 2 seconds. On a change the service exits and launchd starts the new build. The app reopens itself.

The second guard covers a bare `make install`, an `rsync` to workhorse, and an app opened during the swap.

## Check the state

```sh
launchctl print gui/$(id -u)/cz.schovi.amcp | grep -E "state =|pid =|program ="
/Applications/AMCP.app/Contents/MacOS/amcp doctor
ps -U $(id -u) -o pid,lstart,command | grep -i "[a]mcp"
```

- `doctor` prints `"architecture":"subprocess helpers…"` when the service answered. It prints a warning on stderr and `"in-process"` when the service is down.
- A process from a replaced executable shows a `.AMCP-previous-…` path here:

  ```sh
  lsof -p <pid> | grep txt | grep -i amcp
  ```

- Restart the service by hand: `launchctl kickstart -k gui/$(id -u)/cz.schovi.amcp`, or **Start or Restart Service** in the window.

## Not verified live

The login start, the menu bar item, Quit and the Dock-less window have unit tests on their logic only. Check them once on each Mac after the next reinstall.
