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

## Branches and pushing

**A task is done only when its commits are on GitHub.** Several agents can share this checkout, and more than one Mac uses the repo.

1. **Start:** `git fetch origin && git merge --ff-only origin/main`. If it diverged: `git pull --rebase origin main`.
2. **Small change:** work in the shared checkout.
3. **Bigger or unfinished work:** use a worktree.
   - In a T3 thread: `t3_worktree_handoff` with `baseRef` `origin/main` and `startFromOrigin: true`, as the last call of the turn. Never run `git worktree add` by hand there.
   - Child agents that edit in parallel: `delegate_task` with `isolation: "worktree"`.
   - Outside T3: `git worktree add --no-track ../amcp-<topic> -b <branch> origin/main`.
4. **Commit** each finished piece once its checks pass. Stage only your own paths. In the shared checkout, no `git add -A`, `git stash`, `git reset`, `git checkout`, or `git switch`.
5. **Push** right after each commit, without asking.
   - `main`: `git push origin HEAD:main`. Never force-push it.
   - Another branch: `git push -u --force-with-lease --force-if-includes origin <branch>`. Start the subject of unfinished work with `WIP:`.
6. **Finish a branch:** rebase it on `origin/main`, run the checks, push it to `main`. Then remove the worktree and branch your task created, if they are clean.
7. **Before the final answer:** nothing of yours is uncommitted or unpushed. If a push failed, say so first.

These rules are for the maintainer's agents. Everyone else: work in a fork and open a pull request.
