# TCC attribution experiment, not yet run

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
