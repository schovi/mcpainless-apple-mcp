# TCC attribution experiment, partial execution on workhorse


## Observed on 2026-11-12

Host: workhorse, macOS 27.0.1 (26A434), arm64, UID 502, launched through T3 Code.
The user authorized this machine's read-only probes, replacing the disposable-account setup for this run.
No permission dialog, TCC reset, permission grant, reboot or live data modification ran.
No signing identity or credentials were used.

The CLI, direct subprocess helpers and a real GUI-session LaunchAgent all ran.
The LaunchAgent label was `cz.schovi.amcp`; its observed PID was 37215.
`launchctl print gui/502/cz.schovi.amcp` reported `state = running`, with one launch and no previous exit.
The agent was unloaded after verification. Its plist was removed.

| Route | Observed Reminders attribution | Live read result |
|---|---|---|
| T3 → CLI | responsible `com.t3tools.t3code`, accessing `amcp` | EventKit: missing permission; database copies inaccessible |
| T3 → CLI → helper | responsible `com.t3tools.t3code`, accessing `amcp-reminders-helper` | EventKit: missing permission; database copies inaccessible |
| launchd → amcpd → Reminders helper | responsible `amcpd`, accessing `amcp-reminders-helper` | EventKit: missing permission |
| launchd → amcpd → reader helper | FDA responsible/subject `amcpd`, accessing `amcp-reader-helper` | FDA authorization denied; database copies inaccessible |

The CLI's read-only OS open checks returned errno 1 (`Operation not permitted`) for both database paths.
Metadata was accessible. No source bytes were read by those open checks, and SQLite never opened either live database.
No separate FDA attribution record was isolated for the direct CLI/helper route; do not infer an independent reader grant from it.

Evidence came from readable unified logs, filtered to the TCC subsystem and correlated by request ID.
These excerpts omit request IDs and replace the worktree prefix. They contain authorization metadata only:

```text
08:36:44.903626 responsible=com.t3tools.t3code accessing=amcp-reminders-helper requesting=com.apple.calaccessd
08:37:26.391044 responsible=amcpd accessing=amcp-reminders-helper requesting=com.apple.calaccessd
08:37:26.467208 responsible=amcpd accessing=amcp-reader-helper requesting=com.apple.sandboxd
AUTHREQ_CTX: function=TCCAccessRequest, service=kTCCServiceReminders, preflight=yes
AUTHREQ_SUBJECT: subject=<worktree>/.build/out/Products/Debug/amcpd
AUTHREQ_RESULT: authValue=1, authReason=0, authVersion=1
AUTHREQ_CTX: function=TCCAccessRequest, service=kTCCServiceSystemPolicyAllFiles, preflight=no
AUTHREQ_SUBJECT: subject=<worktree>/.build/out/Products/Debug/amcpd
AUTHREQ_RESULT: authValue=0, authReason=5, authVersion=1
```

EventKit's public authorization API reported missing permission. The FDA denial agrees with the OS open failure.
A preflight reports authorization without showing the Reminders consent dialog.
The implementation never called `requestFullAccessToReminders` during these probes.

## Choice from these findings

Use a user LaunchAgent, a mode-0600 Unix socket, same-UID peer checks and supervised subprocess helpers for this unsigned build.
`amcp serve --stdio` relays to the agent and falls back to in-process execution only when the socket is absent or refused.
The reader helper imports no EventKit backend; the Reminders helper imports no Notes or Messages reader.
Both helpers recheck policy and reject other domains.
This narrows executable responsibilities, but does not establish separate TCC subjects.
The observed daemon remains responsible for its children. Do not advertise permission isolation.
XPC bundles and independent signed identities remain deferred because this run forbids signing and cannot validate their grants.

A second agent lifecycle check used synthetic SQLite fixtures and disabled Reminders.
It returned one folder and one chat through the daemon, then unloaded successfully.
Counts represent returned rows, not whole-library totals.

## Bundled onboarding added after this spike

`amcp setup` now prepares a local unsigned `AMCP.app` and opens a native setup window.
Its main executable is `amcpd`, with Reminders usage-description metadata in `Info.plist`.
The setup window and agent use the same bundled executable path; launchd passes `--daemon` to suppress UI.
The Reminders consent API runs only after a human clicks Request Access for an enabled, saved domain.
FDA uses settings navigation, Finder reveal and an executable-path copy. It never attempts an automated grant.

The app bundle and its daemon passed synthetic checks with Reminders disabled.
No real dialog or granted-permission path ran. The observations above still describe the earlier unbundled topology.
Do not infer that this app's UI grant reaches the agent or that helper permissions are independent.

## Manual steps still needed

1. Run `.build/debug/amcp setup` while viewing workhorse's desktop.
2. Select only the domains you need, then click Save Selections.
3. Click Request Access for Reminders, if selected. Approve or deny the native dialog yourself.
4. For Notes or Messages, open Full Disk Access Settings and add the app shown by Show AMCP in Finder.
5. Click Start or Restart Service, then Check Access. Run `scripts/live-smoke.sh` for counts and schema status only.

If an app grant does not reach the daemon, use Copy Daemon Path to identify the exact executable and record new TCC attribution.
This is a manual verification step, not an assertion that granting that path establishes helper isolation.
No automated grant or TCC database edit can replace OS consent.
See `SETUP.md` for usage and the remaining appearance, keyboard and accessibility checks.

The original matrix below remains the release experiment, including clean-account comparisons, XPC, upgrades and macOS 14/15/26.
Only this host's unsigned subprocess topology and denied/preflight paths have evidence so far.

## Question

Does macOS attribute each permission to the intended helper, independently of the MCP client, shim and LaunchAgent?
Treat the attribution claims in `PLAN.md` as hypotheses until this matrix supplies evidence.

Apple documents [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice) as the API for registering bundled LaunchAgents.
Apple's [Reminders access API](https://developer.apple.com/documentation/eventkit/ekeventstore/requestfullaccesstoreminders(completion:)) prompts for read and write access.
Neither document establishes the TCC identity of this proposed helper chain.

## Isolated setup

Use a disposable macOS VM or clean test account, with synthetic Notes, Messages and Reminders data.
Test macOS 14, 15 and 26 separately. Record the exact OS build and architecture.
Use distinct bundle identifiers for the app, agent, reader, Reminders helper and actor.
Record executable paths, bundle metadata, entitlements, signing identity and designated requirements for every build.
Test unsigned development builds separately from stable signed builds when a release identity becomes available.
This note does not authorize signing or credential use.

The harness needs one Reminders authorization probe and one database-copy probe.
The copy probe reports success and schema support only, never database content.
An Automation probe can read the synthetic Notes count through a fixed script; it must not modify data.
The actor must never open databases. The reader must never send Apple Events.

## Launch matrix

| Launcher | Route | Observation |
|---|---|---|
| Terminal | CLI directly to backend | Baseline responsible identity |
| MCP client | stdio shim directly to backend | Host attribution versus executable attribution |
| Terminal and MCP client | shim → registered LaunchAgent | Agent attribution independent of caller |
| LaunchAgent | XPC → each helper | Separate permission identity per helper |
| Relaunch and upgrade | same routes, same identities | Grant retention and identity changes |

For each row, use a fresh VM snapshot or fresh account state.
A human grants only the requested test permission through the normal macOS UI.
Never edit TCC databases, disable SIP, or attempt to grant access with a script.
No reset or permission command should run against the developer's everyday account.

## Procedure

1. Run each probe without grants. Record denial behavior, prompt identity and responsible processes from Console's TCC logs.
2. Grant only the intended helper permission. Record the System Settings entry and rerun all three probes.
3. Deny the host, shim and agent access where the UI permits. Verify that helper behavior remains independent.
4. Restart the agent and client. Repeat after logout and reboot. Compare responsible identities and access results.
5. Replace the bundle with the next build at the same install path. Verify retained grants and repeat the negative probes.

Repeat those steps for each launch route and OS version.
Keep screenshots and sanitized logs with a result table; do not collect personal database content.
Run identity-changing upgrades separately: bundle ID, designated requirement and installation path.
Do not assume a retained permission proves isolation; verify denied peers cannot perform the operation.

## Acceptance and decision

Accept the helper split only when each helper receives its own permission and denied peers cannot reuse it.
The stdio shim and MCP host must work without Full Disk Access or Reminders grants of their own.
The agent must expose a same-user socket and verify XPC clients before the final architecture ships.
A denied probe must return an actionable error without repeated prompts or fallback to a more privileged process.

If attribution follows the host or containing app, document the observed chain before choosing another bundle layout.
Do not claim least privilege from separate executable names alone.
Store the completed matrix here before implementing release onboarding or asserting grant retention across upgrades.
