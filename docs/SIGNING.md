# Signing

macOS ties a permission to the signature of the app, not to its path. `make reinstall` picks the best certificate in your keychain and prints which one it used.

| Certificate | What macOS remembers | Effect |
|---|---|---|
| Developer ID Application (paid account) | Bundle id and team id | Permissions survive rebuilds and certificate renewal |
| Apple Development (free with an Apple Account in Xcode) | The certificate | Permissions reset when Xcode issues a new one, about once a year |
| None, ad hoc | The hash of that build | Every reinstall resets all permissions |

Source: Apple TN3127, "Inside Code Signing: Requirements".

## Get a free certificate

1. Open Xcode → Settings → Accounts and add your Apple Account.
2. Select your team, click **Manage Certificates…**, then **+** → **Apple Development**.
3. Check it: `security find-identity -v -p codesigning`.

To choose a certificate yourself: `make reinstall SIGNING_IDENTITY="<name or hash>"`.
The first signing can show a keychain dialog. Over SSH the login keychain is locked, so signing fails there; the old app stays installed.

## After you change the certificate

Old permission entries no longer match. Remove them, then grant again in the AMCP window:

```sh
make stop
tccutil reset All cz.schovi.amcp
make reinstall
open /Applications/AMCP.app
```

`tccutil` cannot remove an entry that is stored under a file path. In the Full Disk Access list, select each old **amcpd** or **AMCP** row and click **−**.

## Forks

Change the identifier `cz.schovi.amcp` in `Sources/AMCPIPC` and `scripts/reinstall.py` before you distribute your own build.

## Binary releases

A download for other people also needs notarization: the hardened runtime, the entitlement `com.apple.security.automation.apple-events` for sending messages, and a secure timestamp. The scripts do none of this yet.
