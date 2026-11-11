# Security boundaries

This development build runs all backends in one process. It does not isolate TCC permissions between modules.
The MCP client can read any enabled domain that the process can access.

Policy defaults to read for Reminders, Notes and Messages. Off disables listing and dispatch.
Write enables only Reminders create, update and complete. No delete or send tool exists.
Reminders writes persist through EventKit without a confirmation dialog after explicit write enablement.

Database readers open private copies only, including available WAL and SHM sidecars.
They never connect SQLite to live Apple stores. Temporary copies can survive a crash.
Do not use a shared or untrusted temporary directory configuration.

Audit records contain known tool names, backend, timestamp, redacted arguments and coarse outcomes.
They contain no content, recipients, identifiers or raw errors. The owning user can alter the log.
Local files use restrictive permissions, but this build does not encrypt them.

The stdio service opens no network listener and performs no network requests.
SwiftPM fetches dependencies during builds. The MCP client controls what happens to returned data.
Apple content is untrusted input, marked in tool responses and server instructions.

Report security issues privately to the repository owner before public disclosure.
This local-only project has no published security contact yet.
