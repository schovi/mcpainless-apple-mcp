# Working on AMCP

Read [docs/DESIGN.md](docs/DESIGN.md) before you change behavior, and [docs/SECURITY.md](docs/SECURITY.md) before you touch policy, sockets, copies or sending.

## Never

- Write to a live Apple database. Read private copies, with their WAL and SHM files.
- Send a real message or change real Apple data in a test. Use synthetic databases and in-memory stores.
- Open a permission dialog from a tool, a test or a script. Consent needs a click by a person.
- Add a network request, or log Apple content, arguments or identifiers.

## Always

- Add a test for each new branch, parser and SQL variant.
- Describe each new tool and parameter in `ToolDescriptions`. Write it for a model that sees nothing else.
- Run `make test` before you commit, and `make build` after you change an executable or the app bundle.
- Commit `docs/tools.yaml` when a test refreshes it.
- Run `make screenshots` after you change the settings window or the send dialog, and look at the images in `docs/images`.
- Use an imperative commit subject under 72 characters.
- Say plainly what you could not verify, above all permission dialogs and real Apple data.

`make reinstall` stops the running service and replaces the installed app. Run it only when the person asks for it.
