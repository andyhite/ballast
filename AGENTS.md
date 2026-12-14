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

## Roundhouse

For tracked work, read the Kata task, its parent and comments. Verify against the acceptance criteria. Report hardware checks separately from automated results.

Roundhouse guards `AGENTS.md`, `.roundhouse.json` and `.omp/`. Propose changes to these in the handoff instead of editing them on a worker branch.
