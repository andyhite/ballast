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

  package mutating func beginRender() -> (WindowFrame?, DropPreview?, reorder: Bool) {
    defer { reorder = false }
    pendingTrace = nil
    pending = false
    return (focus, destination, reorder)
  }

  package mutating func finishRender(_ rendered: WindowFrame, panel: CGWindowID, width: CGFloat)
    -> Effect
  {
    guard let focus, matches(rendered) else { return Effect() }
    self.panel = panel
    outset = width + FocusOutline.clearance
    guard focus.frame.origin != rendered.frame.origin else { return Effect() }
    return Effect(move: move(to: focus.frame))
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

  private func move(to frame: CGRect) -> (CGWindowID, CGPoint) {
    (panel, frame.insetBy(dx: -outset, dy: -outset).origin)
  }
}
