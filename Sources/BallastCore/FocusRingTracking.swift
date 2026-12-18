import CoreGraphics

/// The window supplies the corner shape: the hovered tile, the dragged window for a
/// projected landing on another display, or nil for a Space Bar button.
package struct DropPreview: Equatable, Sendable {
  package let frame: CGRect
  package let window: WindowID?

  package init(frame: CGRect, window: WindowID?) {
    self.frame = frame
    self.window = window
  }
}

/// The worker can move the existing outline while AppKit draws a new destination.
package struct FocusRingTracking: Sendable {
  package struct Effect {
    package var move: (panel: CGWindowID, origin: CGPoint)?
    package var scheduleRender = false
  }

  private var panel: CGWindowID = 0
  private var outset: CGFloat = 0
  private var focus: WindowFrame?
  private var destination: DropPreview?
  private var pending = false
  private var reorder = false
  /// Where we last put the panel. Only our own successful moves and renders set it, never
  /// a value read back from AppKit, which lags direct WindowServer moves.
  package private(set) var placed: CGPoint?
  package private(set) var pendingTrace: InteractionTrace?

  package init() {}

  package mutating func show(_ next: WindowFrame?, destination target: DropPreview?) -> Effect {
    pendingTrace = InteractionTrace.current
    let previous = focus
    let targetChanged = destination != target
    focus = next
    destination = target
    guard let next, matches(previous), panel != 0 else {
      panel = 0
      placed = nil
      return Effect(scheduleRender: requestRender())
    }
    return Effect(move: move(to: next.frame), scheduleRender: targetChanged && requestRender())
  }

  /// The worker raised `window`. Only then does the outline need ordering below it again;
  /// a move or drag never does.
  package mutating func raised(_ window: WindowID) -> Effect {
    guard focus?.window == window else { return Effect() }
    reorder = true
    pendingTrace = InteractionTrace.current
    return Effect(scheduleRender: requestRender())
  }

  package mutating func beginRender() -> (
    WindowFrame?, DropPreview?, reorder: Bool, placed: CGPoint?
  ) {
    defer { reorder = false }
    pendingTrace = nil
    pending = false
    return (focus, destination, reorder, placed)
  }

  /// `moved` is false when the render skipped a move it knew was identical; the panel then
  /// stays wherever the worker last put it.
  package mutating func finishRender(
    _ rendered: WindowFrame, panel: CGWindowID, width: CGFloat, moved: Bool = true
  ) -> Effect {
    guard let focus, matches(rendered) else { return Effect() }
    self.panel = panel
    outset = width + FocusOutline.clearance
    guard moved else { return Effect() }
    placed = origin(of: rendered.frame)
    return Effect(move: move(to: focus.frame))
  }

  /// The direct move failed, so the panel's position is unknown until a render places it.
  package mutating func moveFailed() -> Bool {
    placed = nil
    return requestRender()
  }

  /// A failed direct move also needs a render, unless one is already queued.
  package mutating func requestRender() -> Bool {
    guard !pending else { return false }
    pending = true
    return true
  }

  private func matches(_ other: WindowFrame?) -> Bool {
    focus?.window == other?.window && focus?.frame.size == other?.frame.size
  }

  private func origin(of frame: CGRect) -> CGPoint {
    frame.insetBy(dx: -outset, dy: -outset).origin
  }

  private mutating func move(to frame: CGRect) -> (panel: CGWindowID, origin: CGPoint)? {
    let target = origin(of: frame)
    guard placed != target else { return nil }
    placed = target
    return (panel, target)
  }
}
