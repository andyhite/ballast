---
description: Read-only deep review of one scope of the codebase
argument-hint: "<scope-name> <what the scope covers...>"
---

Review the following scope of this codebase:

Scope: $1
Covers: $@[2]

This is a read-only review. Do not modify any files.

Before judging anything, read every file in the scope in full, plus enough
of its callers, dependencies, and tests to understand how it's actually used.
Follow code outside the scope only as far as needed to understand behavior at
the boundary; don't review it.

Then look for:
- Bugs: logic errors, unhandled edge cases, race conditions, incorrect error
  handling, broken invariants, type holes
- Gaps: missing validation, missing tests for important paths, unhandled
  states, incomplete or stubbed implementations, TODOs that matter
- Design problems: leaky abstractions, wrong boundaries, duplication,
  dead code, inconsistency with patterns used elsewhere in the repo
- Risks: security, performance, data integrity, and failure modes under
  load or partial failure
- Improvements: simplifications or restructurings with clear payoff

Context: this is a native macOS tiling window manager. It must never crash
on malformed state, must idle at near-zero CPU, and treats (display, Space)
pairs as the unit of layout. Pay particular attention to:

- Stale external state: every AX element, window ID, PID, display ID, and
  Space ID can become invalid between any two calls. Flag any code that
  assumes a window, app, or display still exists, and any AX call whose
  error result is ignored or unwrapped.
- Panic paths: unwraps, force-casts, unchecked indexing, and assertions on
  layout tree state. Tree mutations must leave the tree valid on every
  path, including early returns and errors.
- Event handling: out-of-order, duplicated, coalesced, or missing
  notifications (window created/destroyed, app launch/terminate, Space
  change, display connect/disconnect, sleep/wake, fullscreen). Check for
  feedback loops where our own window moves trigger events we then react to.
- Unresponsive apps: synchronous AX calls to a hung app block the caller.
  Flag any that can stall the main thread or event loop without a timeout.
- Apps that don't cooperate: windows that refuse or clamp a resize, min/max
  size constraints, sheets, popovers, dialogs, and tabbed or
  transient windows that shouldn't be tiled.
- Idle cost: polling, timers, or observers that run when nothing is
  changing, and animation loops that don't fully stop.
- Config reload: behavior on invalid, partial, or mid-write config, and
  whether live state survives a reload cleanly.
- Leaks: observers, event taps, and retained AX/CF objects for windows and
  apps that are gone.

Verify each finding before reporting it. Trace the code path, check whether
it's handled elsewhere, and confirm the problem is real. Mark anything you
couldn't confirm as "suspected" and say what would confirm it. Skip style
nits and anything a linter or formatter would catch. Don't pad the list: ten
real findings beat thirty speculative ones.

Report format:
1. A 3-5 sentence summary of the scope's overall health and its biggest
   problem.
2. Findings ordered by severity (critical / high / medium / low). For each:
   file:line, what's wrong, a concrete scenario where it causes a problem,
   and a suggested fix with a rough effort estimate.
3. Anything in scope you didn't review or couldn't understand, and why.
