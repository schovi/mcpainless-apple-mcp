# amcp

Local MCP bridge for macOS 14+, built with Swift 6.1+ and the official MCP Swift SDK.
Apache-2.0. Development build, with a single process and no permission onboarding yet.

```sh
swift build
swift test
.build/debug/amcp serve --stdio
```

Default policy exposes 11 read tools for Reminders, Notes, Messages and status.
Reminders uses EventKit. Notes and Messages read temporary SQLite copies with WAL/SHM sidecars.
Notes returns lossy plain text Markdown and searches titles. Messages decodes supported attributedBody text.

```sh
.build/debug/amcp doctor
.build/debug/amcp doctor --mcp-config claude
.build/debug/amcp config
.build/debug/amcp config messages off
.build/debug/amcp config reminders write
```

Reminders write mode adds create, update and complete. Notes and Messages remain read-only.
No delete, send, HTTP, daemon registration or permission-request command exists.
The current process needs existing Reminders authorization and database access. This build never prompts for TCC grants.

Policy and redacted `audit.jsonl` live in `~/Library/Application Support/amcp`.
Malformed policy fails closed. Policy changes apply to listing and subsequent calls without restart.

For isolated development, `AMCP_DATA_DIR` selects the policy/audit directory.
`AMCP_MESSAGES_DB` and `AMCP_NOTES_DB` select source databases; readers still copy them before opening SQLite.
These environment settings belong to the server process, not MCP tool arguments.

```sh
python3 Fixtures/synthetic/generate.py
scripts/smoke.sh
AMCP_MESSAGES_DB="$PWD/Fixtures/synthetic/chat.db" \
AMCP_NOTES_DB="$PWD/Fixtures/synthetic/NoteStore.sqlite" \
  .build/debug/amcp doctor
```

Tests and the smoke script use synthetic databases. Reminders write tests use an in-memory store only.
No live Reminders changes, Notes changes or message sends occur during verification.

See [implementation and limits](docs/DESIGN.md), [TCC experiment](docs/TCC_SPIKE.md),
[security boundaries](docs/SECURITY.md), [threat model](docs/THREAT_MODEL.md), and the source [plan](docs/PLAN.md).
Packaging files are unpublished templates.
