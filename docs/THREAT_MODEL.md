# Development threat model

| Threat | Current control | Remaining risk |
|---|---|---|
| Client reads a disabled domain | Policy filters tools and checks every call | Enabled domains expose data to the client |
| SQL injection through arguments | Bound SQLite parameters | A compromised same-user process can replace local files |
| Malformed archived body | Bounded typedstream and gzip/protobuf parsing | Narrow format support, no full fuzzing campaign |
| Prompt injection in Apple content | Untrusted-content marker and MCP instructions | The client must enforce its own trust boundary |
| Contact details leak with Messages | Contacts is a separate policy domain; names join in the daemon | Enabled Contacts exposes names, phones and emails; phone matching on the last 9 digits can collide across country codes, and ambiguous numbers get no name |
| Reminders write without opt-in | Default read policy, explicit domain write mode | Write mode permits changes without per-call confirmation |

The observed TCC responsibility follows the launcher, even with domain-specific subprocess helpers.
The daemon therefore retains responsibility for helper access. Separate processes do not prove separate grants.
Signed XPC bundle identities and a granted-permission matrix remain release requirements.
The private Unix socket checks peer UID in both directions. It trusts callers running as the same user.
The explicit `--in-process` mode uses the CLI host's permission context. The default path never does.

Database snapshots reduce direct access risk but copy private content into temporary storage.
Normal cleanup removes copies; crashes and filesystem snapshots can retain data.
The reader rejects source metadata changes during copying and invalid copies, but file copying is not an atomic database snapshot.

The JSONL log supports inspection, not tamper evidence. The same user can edit policy, audit and binaries.
A successful EventKit save and its outcome log are not one transaction.
No HTTP endpoint exists in this build.

| Threat | Current control | Remaining risk |
|---|---|---|
| Client sends a message the person did not intend | Send is off by default; every message needs a click in a native dialog with recipient and full text | A person who clicks Send without reading. Any process of the same user can script Messages itself |
| Confirmation is switched off and injected text asks the client to send | Off is an explicit choice in the settings window or the CLI, never the default and never an MCP tool. The tool description tells the model that nobody confirms. The audit log records `unconfirmed` | The client model is the only judge of each message. Read and send together can leak private content to any recipient. No allowlist or rate limit exists |
| Injected text becomes script source | Fixed AppleScript template, arguments only, script read from stdin | None known |
| False success or duplicate send | Status comes from the recorded outgoing row; an unknown outcome is never retried | A message that Messages records later than 8 seconds reports `outcome_unknown` |
