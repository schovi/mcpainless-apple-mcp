# Security

## Report a problem

Use **Report a vulnerability** in the Security tab of the GitHub repository. Please do not open a public issue for it.

## What AMCP can reach

| App | macOS permission | AMCP reads | AMCP changes, when you allow writes |
|---|---|---|---|
| Reminders | Reminders | EventKit | Creates, edits and completes reminders |
| Calendar | Calendar | EventKit | Creates events, without invitees |
| Notes | Full Disk Access | A private copy of the Notes database | Nothing |
| Messages | Full Disk Access | A private copy of the Messages database | Sends text through the Messages app |
| Contacts | Contacts | Contacts framework | Nothing |

AMCP makes no network requests and opens no port. It never writes to an Apple database.

## Boundaries

- **Policy.** Each app is off, read or write. The policy applies to the tool list and again to every call, in the service and in the helper.
- **Processes.** The client starts `amcp serve --stdio`, which reads no Apple data. It asks the service over a Unix socket. The service starts one helper per call, and each helper serves only its own apps.
- **Socket.** Mode 0600 in a private directory. Both ends check that the other one runs as the same user.
- **Consent.** Only a click in the settings window opens a macOS permission dialog. No tool can.
- **Copies.** Notes and Messages are read from a copy in a private temporary directory. The copy is deleted after the call. When a helper is killed or crashes, the service deletes its copy after the next timeout or at its next start.
- **Input.** Tool arguments are bound as SQL parameters. The parsers for message and note bodies have size limits and never create archived objects.
- **Audit.** `audit.jsonl` records each call and its outcome, without arguments or content. When AMCP cannot write the log, it refuses the call.

## Sending messages

- `messages_send` exists only with write mode and a running service.
- A native dialog shows the recipient and the full text, and warns when the text is longer than its box. Return does not confirm. No answer in 45 seconds counts as declined. The client cannot answer the dialog.
- The script that talks to Messages is fixed. Recipient and text are arguments and never become script source.
- AMCP reports what Messages recorded. It never repeats a send with an unknown outcome.
- **Ask before every message** can be switched off in the window or with `amcp config send-confirmation off`. No tool can change it. The audit log then records `unconfirmed`.

## What remains

- **Prompt injection.** Apple content is untrusted input. AMCP marks it, but the client and its model decide what to do with it. Reading plus sending without confirmation can leak private data to any recipient. There is no recipient list and no rate limit.
- **Your client.** It receives everything the enabled tools return and passes it to its model.
- **Reminders and Calendar writes** need no confirmation per call.
- **Same-user processes.** A program that runs as you can call the service, edit the policy and change the audit log. It can also script Messages itself.
- **One permission identity.** macOS assigns the access of all helpers to AMCP.app. The helpers limit code, not permissions.
- **Contact names.** Phone numbers match on their last 9 digits, so two numbers that differ only in the country code collide. A number that belongs to two contacts gets no name.
- **Temporary copies** are not encrypted by AMCP and can reach file system snapshots.
