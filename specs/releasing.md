# Releasing Biscotti

Biscotti updates itself with [Sparkle 2](https://sparkle-project.org). The app reads its update feed from the **latest GitHub release**:

- Feed (`SUFeedURL` in `App/Resources/Info.plist`): `https://github.com/scosman/Biscotti/releases/latest/download/appcast.xml`
- Download (the appcast's enclosure, and the README link): `https://github.com/scosman/Biscotti/releases/latest/download/Biscotti.dmg`

So every release carries two assets, `Biscotti.dmg` and `appcast.xml`. Nothing about updates is committed to the repo per release.

Update behaviour (Info.plist): automatic checks are on by default and run daily, with no permission prompt. Users can turn them off in Settings → General. System profiling is off. Updates are never installed silently: Sparkle shows its standard update window. The updater contacts only github.com and GitHub's download hosts, and sends nothing about the user.

## One-time setup: the signing key

Sparkle checks an EdDSA signature on every update, on top of the Developer ID signature and notarization.

1. On the release Mac, run `make sparkle-tools`. This fetches Sparkle's pinned release tools into `.tools/sparkle-<version>/bin/`.
2. Run `.tools/sparkle-<version>/bin/generate_keys`. It creates the private key in your login Keychain and prints the public key. If a key already exists, it prints the existing public key.
3. Paste the public key into `SUPublicEDKey` in `App/Resources/Info.plist`, replacing `REPLACE_WITH_SPARKLE_PUBLIC_ED_KEY`, and remove the TODO comment there. Commit it.
4. Back up the private key: `generate_keys -x private-key-file`. Store it in your password manager, then delete the file. If the key is lost, installed copies can't verify new updates.

Until step 3 is done, the app runs with updates off: `UpdaterConfiguration.isConfigured` rejects the placeholder key, the "Check for Updates…" menu items are hidden, and Settings says updates are not set up.

## Every release

1. **Bump the versions** in `App/project.yml` (Biscotti target):
   - `MARKETING_VERSION`: the version users see (`CFBundleShortVersionString`).
   - `CURRENT_PROJECT_VERSION`: a whole number, **higher than the last release's, every release**. Sparkle compares this (`CFBundleVersion`), not the marketing version. If it doesn't go up, nobody is offered the update. `make appcast` refuses a build that isn't higher than the live appcast's.
2. **Build, sign, notarize, and staple** the app, and package it as `Biscotti.dmg`, as before. The DMG must contain `Biscotti.app` at its root.
3. **Write the appcast:** `make appcast DMG=path/to/Biscotti.dmg`. This:
   - mounts the DMG and reads the app's `CFBundleShortVersionString`, `CFBundleVersion`, and `LSMinimumSystemVersion` (15.0);
   - refuses an app whose `SUPublicEDKey` is still the placeholder;
   - signs the DMG with `sign_update` (uses the Keychain key; macOS may ask for access);
   - writes `appcast.xml` next to the DMG.
4. **Create the GitHub release** and attach both `Biscotti.dmg` and `appcast.xml` **before publishing it**. The feed and the download URL both point at `latest`, so the release that is published as latest must carry both files, and they must match: the appcast's signature and length are for that exact DMG. If you rebuild the DMG, run `make appcast` again.
5. **Publish.** The `Release check` workflow (`.github/workflows/release-check.yml`) then checks that the latest release has both assets and that both `latest/download` URLs resolve.

Installed copies pick the release up at their next daily check, or straight away from **Check for Updates…** (app menu, menu-bar menu, or Settings).

## Upgrading Sparkle

The app's Sparkle package (`App/project.yml`, `exactVersion: 2.11.0`) and the release tools (`SPARKLE_VERSION` + `SPARKLE_SHA256` in the `Makefile`) are pinned together. Bump both at once.
