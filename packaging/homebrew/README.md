# Local source formula

`prepare.py` archives committed `HEAD` and renders a concrete, checksummed `Formula/amcp-local.rb`.
The source URL uses `file://`. No release, tap remote or hosting service is required.
Commit source changes before generating the archive.
SwiftPM can fetch build dependencies; the installed service performs no network requests.

```sh
python3 packaging/homebrew/prepare.py .build/homebrew
```

Use a new local tap directory. Do not replace an existing tap:

```sh
mkdir -p "$(brew --repository)/Library/Taps/amcp/homebrew-local/Formula"
cp .build/homebrew/Formula/amcp-local.rb \
  "$(brew --repository)/Library/Taps/amcp/homebrew-local/Formula/amcp-local.rb"
HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 \
  brew install --build-from-source amcp/local/amcp-local
HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 \
  brew test amcp/local/amcp-local
```

Do not set `HOMEBREW_NO_INSTALL_FROM_API=1`: this host attempted to clone Homebrew/core when that setting was present.
The verification stopped that attempt, removed its incomplete core tap, and retried with the default API mode.
`brew test` may install Homebrew's own Ruby test dependencies and enable developer mode.
Restore developer mode afterward only if it was previously off.

The formula installs `amcp`, `amcpd`, `amcp-reader-helper` and `amcp-reminders-helper` beside each other.
It does not register the agent, request permissions, invoke signing tools or publish anything.
Run `amcp setup` to choose domains and start the bundled background service.
`amcp setup --prepare` creates the local app without opening its window or requesting permissions.
The formula test exercises preparation with a temporary data directory.
The app contains copied executables and remains after a Homebrew uninstall; quit setup before refreshing it after an upgrade.
Use `amcp uninstall-agent` before removing the package if you registered it.

```sh
HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_AUTOREMOVE=1 \
  brew uninstall amcp/local/amcp-local
```

Remove only the local tap directory you created when you no longer need it.
Audit logs, policy and existing TCC grants are not package files and are retained.
Source builds have no verified stable TCC identity across upgrades.

## Verification on workhorse, 2026-11-12

Source commit: `f87d46c`. Source archive SHA256:
`ca4bd06da61a274a6ff142f1d14c90388eaeda17b8a740a4d52896d45918d182`.
Homebrew version: 7.0.13. macOS: 27.0.1 (26A434).
The verification used an isolated local tap named `amcp/iteration2-check`.

```text
==> Installing amcp-local from amcp/iteration2-check
==> swift build --disable-sandbox -c release
🍺  /opt/homebrew/Cellar/amcp-local/0.1.0-local: 15 files, 12.1MB, built in 43 seconds
==> Testing amcp/iteration2-check/amcp-local
==> /opt/homebrew/Cellar/amcp-local/0.1.0-local/bin/amcp --help
==> /opt/homebrew/Cellar/amcp-local/0.1.0-local/bin/amcp doctor --helpers
Uninstalling /opt/homebrew/Cellar/amcp-local/0.1.0-local... (15 files, 12.1MB)
amcp-local installed: false
```

Installed release binaries also passed synthetic helper smoke: one folder, one chat, and Reminders disabled by policy.
The temporary tap was removed, and Homebrew developer mode was restored to off.
No live Reminders write, message send, permission grant or signing command ran.
