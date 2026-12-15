import CoreGraphics
import Foundation

extension CompareSession {
  package func contains(_ id: WindowID) -> Bool {
    switch phase {
    case .picking(let left, _): left.window == id
    case .active(let left, let right, _): left.window == id || right.window == id
    case .idle, .returning: false
    }
  }

  package enum Callback: Sendable {
    case select(WindowID)
    case resize(CGFloat)
    case dismiss
    case escape
  }
}

extension SpaceSession {
  /// Only the presentation that issued a callback can change the pair. Escape is picker-only.
  package mutating func updateComparison(
    _ callback: CompareSession.Callback, id: UUID, desktop: some CompareDesktop,
    config: Configuration = .defaults, minimums: [WindowID: CGSize] = [:], fixed: Set<WindowID> = []
  ) throws(CompareRefusal) {
    guard comparison.id == id else { throw .wrongPhase }
    if case .escape = callback, !comparison.handlesEscape { return }
    guard !endComparisonIfFocusMoved(desktop: desktop) else { return }
    switch callback {
    case .select(let window):
      try selectComparison(
        window, desktop: desktop, config: config, minimums: minimums, fixed: fixed)
    case .resize(let delta):
      try resizeComparison(by: delta, desktop: desktop)
      endComparisonIfFocusMoved(desktop: desktop)
    case .dismiss, .escape:
      endComparison(.dismiss, desktop: desktop)
    }
  }

  /// Plan first: an invalid shortcut isn't navigation. Never commit a partner's home Space
  /// as focused merely because the user switched sides of the comparison.
  package mutating func beginAction(
    _ action: WindowAction, context: ActionContext, desktop: some CompareDesktop
  ) -> (ActionStep, ActionRollback) {
    let (step, rollback) = WindowActions.begin(
      action, model: &model, setup: setup, context: context)
    guard comparison.id != nil, step != .none else { return (step, rollback) }
    let proposed = model
    model = rollback.model
    let exit: CompareSession.Exit
    switch step {
    case .focus(let id): exit = .activated(id)
    case .show(let space) where proposed.focusedSpace != model.focusedSpace:
      exit = proposed.focusTarget.map(CompareSession.Exit.activated) ?? .navigate(space)
    case .show(let space): exit = .navigate(space)
    default: exit = .interrupted
    }
    if case .activated(let id) = exit, isComparing(id) {
      desktop.activate(id)
      return (.none, rollback)
    }
    let previous = comparison
    let restored = endComparison(exit, desktop: desktop)
    guard desktop.isCurrent() else { return (.none, rollback) }
    if let focused = desktop.comparisonFocus, !previous.contains(focused) {
      return (.none, rollback)
    }
    if !restored, exit == .interrupted { return (.none, rollback) }
    model = proposed
    return (step, rollback)
  }
}
