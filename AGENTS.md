# Ballast

Native macOS tiling window manager. Swift core, AppKit integration, SwiftUI controls. Kata project: `ballast`.

Windows belong to global Spaces. A display setup assigns each Space a display and a layout. Docking and undocking MUST preserve Space membership and window order.

## Build and check

Run from the checkout root on macOS with Xcode selected.

- Build: `scripts/build` produces `Ballast.app`.
- Focused core tests: `swift test --filter <name>`.
- Full check: `scripts/check` runs Swift lint, automated tests and the app build. Roundhouse invokes it through `roundhouse verify`.

If `scripts/build` is absent, run `scripts/check` for the macOS toolchain check only. A toolchain pass is not evidence that the app builds or tests pass.

Keep automated checks noninteractive and worktree-local. NEVER launch the window manager, request Accessibility access or move real windows during automated checks.

## Commits and releases

Use Conventional Commits: `type(scope): summary` (scope optional). Write the summary for release notes. The highest bump since the latest `vX.Y.Z` tag on `origin` wins:

- `fix:` or `perf:` → patch. `feat:` → minor.
- `!` before the colon or a `BREAKING CHANGE:` footer → major, or minor before 1.0. Use `--major` explicitly for 1.0.
- Other types (`docs`, `test`, `chore`, `ci`, etc.) alone skip release.

Run `scripts/test-release` for release logic. Preview with `scripts/release --dry-run`. Append `--patch`, `--minor` or `--major` to preview or force a specific bump. NEVER hand-edit release versions or create release tags.

Release candidates: `scripts/release {--dry-run | --publish} --rc` targets the next stable version as `vX.Y.Z-rc.N` with the next build number, publishes a GitHub prerelease that is never latest, and never advances stable version inference or the stable download. README documents selecting a candidate.

Publish ONLY on explicit user approval, from clean `main` synced with GitHub on Apple Silicon. `scripts/release --publish` increments the version and build, commits `chore(release): vX.Y.Z`, pushes main, notarizes, and publishes `Ballast.dmg` with categorized notes. Retry a pending version commit without an override. Verify the [latest download](https://github.com/andyhite/ballast/releases/latest/download/Ballast.dmg) against the built DMG. Neither publishing nor notarization belongs in automated checks.

## Supervised interactive testing

With the user's explicit approval for the current session and while they supervise, you MAY use computer control to launch Ballast, switch layouts and Spaces, and move, resize or drag real windows. The user MUST grant any required macOS permissions.

Stay within the approved scope. Stop on user intervention or loss of control. Restore the starting layout, window order and focus when finished unless the user directs otherwise. This exception NEVER applies to automated checks or unattended workers.

## Roundhouse

For tracked work, read the Kata task, its parent and comments. Verify against the acceptance criteria. Report hardware checks separately from automated results.

Roundhouse guards `AGENTS.md`, `.roundhouse.json` and `.omp/`. Propose changes to these in the handoff instead of editing them on a worker branch.
