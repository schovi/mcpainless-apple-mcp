# Sign AMCP with your Developer ID

`make reinstall` now signs with `Developer ID Application` by default.

## Why

macOS ties each permission to the app's signature requirement, not to its path.

| Identity | Requirement contains | Effect |
|---|---|---|
| Ad hoc | The hash of that exact build | Every build loses all permissions |
| Apple Development | The certificate name. That certificate expires after one year | Permissions reset when Xcode issues a new certificate |
| Developer ID Application | Bundle id `cz.schovi.amcp` and team id `CVAAAV377A` | Permissions survive rebuilds, upgrades and certificate renewal |

Source: Apple TN3127, "Inside Code Signing: Requirements".

## Steps on the primary Mac

1. Check that the identity exists:

   ```sh
   security find-identity -v -p codesigning
   ```

   The list must show `Developer ID Application: David Schovanec (CVAAAV377A)`. On 2026-11-12 it did.

2. Build, sign and install:

   ```sh
   make reinstall
   ```

   The first run shows a keychain dialog: "codesign wants to sign using key ...". Click **Always Allow**.
   To name the identity in full: `make reinstall SIGNING_IDENTITY="Developer ID Application: David Schovanec (CVAAAV377A)"`.

3. Verify the signature:

   ```sh
   codesign --verify --strict --verbose=2 /Applications/AMCP.app
   codesign -d -r- /Applications/AMCP.app
   ```

   The second command must print `certificate leaf[subject.OU] = CVAAAV377A`.
   It must not print `Apple Development`.

4. Reset the old permissions once. They belong to the old signature and no longer match:

   ```sh
   tccutil reset All cz.schovi.amcp
   ```

   This removes the Reminders, Contacts, Full Disk Access and Automation entries for AMCP only.

5. Grant again:

   1. `open /Applications/AMCP.app`
   2. Click **Request Access…** for Reminders and for Contacts.
   3. Open **Full Disk Access Settings…**. If an AMCP row is still there, remove it with **−**. Add `/Applications/AMCP.app` and enable it.
   4. For sending: enable **Allow sending messages**, save, click **Request Access…** under Sending messages.
   5. Click **Start or Restart Service**, then **Check Access**.

After this, `make reinstall` keeps every permission.

## If the identity is missing

Only the Account Holder of the team can create it.

1. Xcode → Settings → Accounts → select the team → **Manage Certificates…**
2. Click **+** → **Developer ID Application**.
3. Run step 1 again.

Without Xcode: developer.apple.com → Certificates, IDs & Profiles → Certificates → **+** → Developer ID Application. Create the signing request in Keychain Access → Certificate Assistant → Request a Certificate From a Certificate Authority. Download the certificate and open it.

## workhorse

Do not sign there. Over SSH the login keychain is locked, so `codesign` fails.

1. Sign on the primary Mac (steps 1 to 3).
2. Copy the signed app:

   ```sh
   rsync -a --delete /Applications/AMCP.app/ workhorse:/Applications/AMCP.app/
   ```

   `rsync` adds no quarantine flag, so Gatekeeper does not ask for notarization.

3. On workhorse's screen (`open vnc://workhorse`), do steps 4 and 5. Permissions are stored per Mac.

## Not needed now: notarization

Notarization matters only when another person downloads the app, for example through a Homebrew cask.
The scripts do not do it. It needs three changes, and none is tested here:

- Sign with `--options runtime --timestamp` and an entitlements file. The hardened runtime blocks Apple Events without `com.apple.security.automation.apple-events`. Check Reminders and Contacts access again after you enable it.
- `ditto -c -k --keepParent AMCP.app AMCP.zip`, then `xcrun notarytool submit AMCP.zip --keychain-profile <profile> --wait`.
- `xcrun stapler staple AMCP.app`.
