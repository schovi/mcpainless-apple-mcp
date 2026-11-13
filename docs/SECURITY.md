# Security boundaries

The stdio shim forwards each request to a user daemon, which launches domain-specific subprocess helpers. The shim reads no Apple data.
Both Unix socket peers verify the same UID. The socket uses mode 0600 inside a private directory.
The reader helper has no EventKit backend; the Reminders helper has no Notes or Messages reader.
The Contacts helper reads only Contacts. The daemon joins contact names into Messages results.
The reader never receives contact records, only normalized handle keys for a `contact` filter.
Helpers validate domain ownership and reload policy. The explicit `--in-process` mode retains the original module boundaries.
The TCC spike attributed agent-launched helper access to amcpd. This build does not establish separate helper TCC grants.
The MCP client can read any enabled domain that the responsible process can access.

Policy defaults to read for Reminders, Notes, Messages and Contacts. Off disables listing and dispatch.
Contacts has no write mode. `contacts_search` returns names, phone numbers and emails to the client.
Write enables Reminders create, update and complete, and Messages send. No delete tool exists.
Every send needs a click on Send in a native dialog that shows the recipient and the full text. The MCP client cannot answer that dialog.
Return does not confirm, an unanswered dialog expires after 45 seconds, and both count as declined.
**Ask before every message** can be switched off in the Messages card, or with `amcp config send-confirmation off`. No MCP tool changes it.
Then every send leaves at once and no person sees it first. Text that the client reads in a message, note or reminder can then cause a send.
The send script is a fixed template; recipient and text arrive as arguments, never as script source.
AMCP reports a send from the outgoing row that Messages records, and never repeats a send whose outcome is unknown.
Reminders writes persist through EventKit without a confirmation dialog after explicit write enablement.

The setup window persists policy and exposes explicit permission actions for selected domains.
Only a human click on Request Access invokes Reminders or Contacts consent. No MCP permission-request tool exists.
Full Disk Access remains a manual System Settings grant.
The local unsigned app bundles the same daemon executable for UI and background use; grant inheritance remains unverified.
Setup's service button changes the agent's executable path and disconnects active sessions during restart.

Database readers open private copies only, including available WAL and SHM sidecars.
They never connect SQLite to live Apple stores. Temporary copies can survive a crash.
Do not use a shared or untrusted temporary directory configuration.

Audit records contain known tool names, backend, timestamp, redacted arguments and coarse outcomes.
They contain no content, recipients, identifiers or raw errors. The owning user can alter the log.
Local files use restrictive permissions, but this build does not encrypt them.

The daemon opens only a Unix socket. The service performs no network requests.
SwiftPM fetches dependencies during builds. The MCP client controls what happens to returned data.
Apple content is untrusted input, marked in tool responses and server instructions.

Report security issues privately to the repository owner before public disclosure.
This local-only project has no published security contact yet.
