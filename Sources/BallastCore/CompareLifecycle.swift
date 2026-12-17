import CoreGraphics
import Foundation

extension CompareSession {
  /// Keep just the window identities across a reveal, not the old layouts or presentation.
  struct Panes: Equatable, Sendable {
    let original: WindowID
    let partner: WindowID?

    func contains(_ id: WindowID) -> Bool { id == original || id == partner }
  }

  var panes: Panes? {
    switch phase {
    case .picking(let left, _): Panes(original: left.window, partner: nil)
    case .active(let left, let right, _): Panes(original: left.window, partner: right.window)
    case .idle, .returning: nil
    }
  }

  package func contains(_ id: WindowID) -> Bool { panes?.contains(id) == true }

  /// Both home layouts were reserved. A display change has its own settled placement pass.
  package func needsPlacement(after prior: CompareSession, desktop: some CompareDesktop) -> Bool {
    prior.id != nil && id == nil && desktop.isCurrent()
  }

  package enum Callback: Sendable {
    case select(WindowID)
    case resize(CGFloat)
    case dismiss
    case escape
  }
}

extension SpaceDesktop {
  /// A click can precede its notification while a Space switch is writing frames.
  @discardableResult
  package func activate(_ window: WindowID, after rollback: ActionRollback?) -> Bool {
    guard let panes = rollback?.panes else { return activate(window) }
    guard let desktop = self as? any CompareDesktop else { return false }
    return desktop.activate(window, from: panes)
  }
}

extension CompareDesktop {
  @discardableResult
  func activate(_ window: WindowID, from panes: CompareSession.Panes) -> Bool {
    func current() -> Bool {
      guard isCurrent() else { return false }
      guard let focused = comparisonFocus else { return true }
      return focused == window || panes.contains(focused)
    }
    return current() && activate(window, confirming: current)
  }
}

extension SpaceSession {
  /// Release both home layouts before the first pass with the new geometry.
  package mutating func prepareConfigurationRetile(
    geometryChanged: Bool, displaysChanged: Bool, desktop: some CompareDesktop
  ) -> Bool {
    guard geometryChanged || displaysChanged else { return false }
    endComparison(.interrupted, desktop: desktop)
    return true
  }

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
    var context = context
    context.arranged = reflows.arranged[model.focusedSpace]
    let (step, rollback) = WindowActions.begin(
      action, model: &model, setup: setup, context: context)
    guard let panes = comparison.panes, step != .none else { return (step, rollback) }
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
      desktop.activate(id, from: panes)
      return (.none, rollback)
    }
    // Returning a borrowed window can change focus before we commit the plan.
    if exit == .interrupted, let partner = panes.partner, desktop.comparisonFocus == partner {
      endComparison(exit, desktop: desktop)
      return (.none, rollback)
    }
    let restored = endComparison(exit, desktop: desktop)
    guard desktop.isCurrent() else { return (.none, rollback) }
    if let focused = desktop.comparisonFocus, !panes.contains(focused) {
      return (.none, rollback)
    }
    if !restored, exit == .interrupted { return (.none, rollback) }
    model = proposed
    var navigation = rollback
    navigation.panes = panes
    return (step, navigation)
  }
}
