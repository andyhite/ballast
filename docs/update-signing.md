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

## The update feed

Installed copies read `https://github.com/andyhite/ballast/releases/latest/download/appcast.xml`, the `appcast.xml` asset of the latest stable GitHub release. Each stable release carries its own feed with one item: that release's build, version, minimum macOS and release notes, and the versioned DMG at `https://github.com/andyhite/ballast/releases/download/vX.Y.Z/Ballast-X.Y.Z-B.dmg`. The item carries the DMG's EdDSA signature, and the feed itself is signed and names `io.github.andyhite.ballast`. `Ballast.dmg` beside it stays the permanent manual download.

`scripts/release --publish` writes the feed with `scripts/appcast` after notarization, from the exact DMG it uploads. Release candidates (`--rc`), `--local`, `--dry-run` and plain `scripts/release` runs never write or upload a feed.

### Publishing a stable release

1. On the release Mac, check the key: `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account ballast -p` MUST print `SUPublicEDKey`. A stable publish checks this before it commits anything, and stops if the key is missing or different.
2. Run `scripts/release --publish`. Allow the keychain prompts from `generate_keys` and `sign_update`.
3. The script uploads both DMGs and `appcast.xml` into a private draft release and checks each uploaded file's size and SHA-256 against the local files. Only then does it publish the draft as latest, so the feed and its DMG go public together.
4. Confirm the feed: `curl -L https://github.com/andyhite/ballast/releases/latest/download/appcast.xml` shows the new build and a `sparkle-signatures` comment.

If an upload stops or a file arrives damaged, the draft stays private and the live feed is unchanged. Retry `scripts/release --publish` without a version override. If `main` advanced, preview with `scripts/release --dry-run --rebuild`, then use `scripts/release --publish --rebuild` to include the new commits in a fresh build of the pending version. The script replaces the leftover draft. Never upload or edit `appcast.xml` by hand; any change breaks its signature.

## If the key is lost

Installed copies trust only the key they shipped with, and key rotation is off. A release signed with a new key cannot update them. Put the new public key in `Resources/Info.plist`, release, and tell users to install that release once by hand from the [latest DMG](https://github.com/andyhite/ballast/releases/latest/download/Ballast.dmg). The DMG stays available for manual installs.
