# Update signing keys

Maintainer notes for the EdDSA key that signs Ballast's Sparkle updates. Users never need this.

## What Ballast trusts

`Resources/Info.plist` sets how the bundled Sparkle updater decides what to trust:

- `SUFeedURL` is `https://github.com/andyhite/ballast/releases/latest/download/appcast.xml`.
- `SUPublicEDKey` is the base64 public half of the maintainer key. Without it, the updater refuses to start.
- `SURequireSignedFeed`, `SURequireFeedBundleIdentifier` and `SUVerifyUpdateBeforeExtraction` reject any feed, or any archive, not signed by that key. The feed must also name `io.github.andyhite.ballast`.
- `SUSignedFeedFailureExpirationInterval` is `0`, so a bad feed signature never expires into acceptance. This also turns off Sparkle's key rotation fallback.
- `SUAutomaticallyUpdate`, `SUAllowsAutomaticUpdates`, `SUEnableAutomaticChecks` and `SUAllowsPackageUpdates` are off. No update installs without the user.

`scripts/verify` refuses a Developer ID build with no valid `SUPublicEDKey`. Ad-hoc local builds need no key or other release secret.

## Create the key once

Run these steps on the release Mac, outside any automated job.

1. Fetch Sparkle's tools: `swift package resolve`.
2. Create the key in your login keychain under Ballast's account: `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account ballast`. Allow the keychain prompt. The tool prints the public key.
3. Put the public key in `Resources/Info.plist` as `SUPublicEDKey` and commit it. The public key is not secret.
4. Back up the private key: `generate_keys --account ballast -x <file>` writes it to a file. Store that file's contents in your password manager, then delete the file.

To print the public key again, run `generate_keys --account ballast -p`. It MUST match `SUPublicEDKey`.

To restore the key on another Mac, save the backup to a file and run `generate_keys --account ballast -f <file>`. Then delete the file.

## Keep the private key private

- Never commit the private key, paste it into an issue or comment, or pass it to a command whose output is logged.
- Sparkle's `sign_update --account ballast` reads the key from the keychain, so release signing needs no key file.
- Tests create throwaway keys for each run. They never read the keychain.

## If the key is lost

Installed copies trust only the key they shipped with, and key rotation is off. A release signed with a new key cannot update them. Put the new public key in `Resources/Info.plist`, release, and tell users to install that release once by hand from the [latest DMG](https://github.com/andyhite/ballast/releases/latest/download/Ballast.dmg). The DMG stays available for manual installs.
