import CoreGraphics

package struct BarAutoHide {
  package enum Phase { case hidden, shown, dismissing }

  /// Each effect replaces the previous delay. No effect leaves it running.
  package enum Effect: Equatable {
    case cancel, reveal
    case schedule(Duration)
  }

  package struct Layout {
    let panel: CGRect
    let spaces: CGRect
    let apps: CGRect
    let phase: Phase

    package init(panel: CGRect, spaces: CGRect, apps: CGRect, phase: Phase) {
      self.panel = panel
      self.spaces = spaces
      self.apps = apps
      self.phase = phase
    }
  }

  private var enabled = false
  private var pending = BarHover.stay
  package var pressed = false

  package init() {}

  package mutating func configure(enabled: Bool) -> Phase? {
    guard self.enabled != enabled else { return nil }
    self.enabled = enabled
    pressed = false
    cancelPending()
    return enabled ? .hidden : .shown
  }

  package mutating func cancelPending() { pending = .stay }

  package mutating func track(_ point: CGPoint, menuOpen: Bool, in layout: Layout) -> Effect? {
    let dismissing = layout.phase == .dismissing
    let action = BarHover.action(
      at: point, panel: layout.panel, spaces: layout.spaces, apps: layout.apps,
      visible: layout.phase == .shown, dismissing: dismissing, engaged: pressed || menuOpen)
    guard action != pending else { return nil }
    pending = .stay
    guard action != .stay else { return .cancel }
    if action == .reveal && dismissing { return .reveal }
    pending = action
    return .schedule(.milliseconds(action == .reveal ? 40 : 350))
  }

  /// Visibility to apply when the delay elapses, unless it was cancelled.
  package mutating func expire() -> Bool? {
    guard pending != .stay else { return nil }
    defer { pending = .stay }
    return pending == .reveal
  }

  // A transparent part of the strip must not eat clicks on the window underneath.
  package func ignoresMouse(at point: CGPoint, in layout: Layout) -> Bool? {
    guard enabled else { return nil }
    let frame = layout.panel
    let local = CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
    let hit = layout.spaces.contains(local) || layout.apps.contains(local)
    let inStrip = point.y <= frame.minY + ScreenArea.barHeight
    return !pressed && (layout.phase != .shown || !hit || !inStrip)
  }
}
