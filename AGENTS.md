# Working on AMCP

## Scope and privacy

- Read `docs/PLAN.md` and the relevant design notes before changing behavior.
- Never write live Apple databases. Query private copies, including available WAL and SHM files.
- Test with synthetic databases and mocked Reminders writes. Never send real messages or modify live Apple data during verification.
- Never grant or bypass TCC automatically. Consent requires an explicit user action.
- Keep runtime offline. Do not print Apple content, identifiers, credentials or secrets in logs.

## Validation

- Run `swift build` and `swift test` after logic or multi-file changes and before committing.
- Run `swift build -c release` when changing executables, app preparation or packaging.
- Fix proven local failures without weakening checks. Report blockers and unverified native UI or permission behavior plainly.

## Commit and push regularly

- Commit each small logical change as soon as its checks pass. Do not accumulate unrelated finished work.
- Use an imperative subject under 72 characters. Explain a non-obvious decision in the body.
- Push each verified commit to the configured feature branch when the session and machine permit pushing.
- Follow explicit local-only restrictions. Workhorse does not push; leave its commits local for transfer to the primary Mac.
- Never create a remote, publish a repository, merge, or push to a protected branch without authorization.

When pushing is unavailable or forbidden, report the local commit hashes and the reason. Continue authorized local work.
