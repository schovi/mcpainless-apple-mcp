# Development threat model

| Threat | Current control | Remaining risk |
|---|---|---|
| Client reads a disabled domain | Policy filters tools and checks every call | Enabled domains expose data to the client |
| SQL injection through arguments | Bound SQLite parameters | A compromised same-user process can replace local files |
| Malformed archived body | Bounded typedstream and gzip/protobuf parsing | Narrow format support, no full fuzzing campaign |
| Prompt injection in Apple content | Untrusted-content marker and MCP instructions | The client must enforce its own trust boundary |
| Reminders write without opt-in | Default read policy, explicit domain write mode | Write mode permits changes without per-call confirmation |

The process has the union of its host's available permissions; module separation does not enforce least privilege.
The daemon and helper split remains a release requirement, subject to the TCC experiment.

Database snapshots reduce direct access risk but copy private content into temporary storage.
Normal cleanup removes copies; crashes and filesystem snapshots can retain data.
The reader rejects source metadata changes during copying and invalid copies, but file copying is not an atomic database snapshot.

The JSONL log supports inspection, not tamper evidence. The same user can edit policy, audit and binaries.
A successful EventKit save and its outcome log are not one transaction.
No HTTP endpoint, message sender or script actor exists in this build.
