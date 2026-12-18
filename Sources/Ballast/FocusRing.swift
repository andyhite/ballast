import AppKit
import BallastCore
import SwiftUI
import Synchronization

@MainActor
final class FocusRing {
  private let ring = RingPanel()
  private let highlight = RingPanel(preview: true)
  private var focus: WindowFrame?
  private var destination: DropPreview?
  private var borderColor: String?
  private var thickness = CGFloat(Configuration.defaultBorderWidth)

  // Only the panel number crosses threads, never an NSWindow or view.
  private nonisolated let tracking = Mutex(FocusRingTracking())

  init() {
    let redraw: @Sendable (Notification) -> Void = { [weak self] _ in
      MainActor.assumeIsolated { self?.render(redraw: true) }
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil,
      queue: .main, using: redraw)
    NotificationCenter.default.addObserver(
      forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main,
      using: redraw)
  }

  /// Redraw even when the focused window hasn't moved.
  func configure(_ config: Configuration) {
    guard config.borderColor != borderColor || CGFloat(config.borderWidth) != thickness else {
      return
    }
    borderColor = config.borderColor
    thickness = CGFloat(config.borderWidth)
    ring.drawing.color = config.customBorderColor
    render(redraw: true)
  }

  nonisolated func show(_ focus: WindowFrame?, destination: DropPreview?) {
    updateTracking { $0.show(focus, destination: destination) }
  }

  /// The worker raised `window`; the ring has to follow it to the new depth.
  nonisolated func raised(_ window: WindowID) {
    updateTracking { $0.raised(window) }
  }

  private nonisolated func updateTracking(
    _ update: (inout FocusRingTracking) -> FocusRingTracking.Effect
  ) {
    let schedule = tracking.withLock { state in
      let effect = update(&state)
      // Keep the move under the lock so a newer frame can't overtake it.
      if let move = effect.move {
        guard WindowGeometry.moveOverlay(move.panel, to: move.origin) else {
          return state.moveFailed() || effect.scheduleRender
        }
        state.pendingTrace?.feedback()
      }
      return effect.scheduleRender
    }
    if schedule { DispatchQueue.main.async { self.render(redraw: false) } }
  }

  private func render(redraw: Bool) {
    let (trace, (focus, destination, reorder, placed)) = tracking.withLock {
      ($0.pendingTrace, $0.beginRender())
    }
    InteractionTrace.interval(.overlay, using: trace) {
      draw(focus, destination: destination, reorder: reorder, placed: placed, redraw: redraw)
      trace?.feedback()
    }
  }

  private func draw(
    _ focus: WindowFrame?, destination: DropPreview?, reorder: Bool, placed: CGPoint?,
    redraw: Bool
  ) {
    let targetChanged = redraw || self.destination != destination
    if self.focus?.window != focus?.window || self.focus?.frame.size != focus?.frame.size,
      let focus
    {
      ring.drawing.corners = WindowGeometry.corners(of: focus.window.number)
    }
    if let destination, self.destination?.window != destination.window || self.destination == nil {
      highlight.drawing.corners =
        destination.window.map { WindowGeometry.corners(of: $0.number) } ?? [6, 6, 6, 6]
    }
    self.focus = focus
    self.destination = destination
    guard let focus else {
      ring.orderOut(nil)
      highlight.orderOut(nil)
      return
    }
    let height = NSScreen.screens.first?.frame.height ?? 0
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let width = FocusOutline.width(thickness, increaseContrast: contrast)
    let dropWidth: CGFloat = contrast ? 4 : 2
    let frame = FocusOutline.ring(around: focus.frame, width: width, primaryHeight: height)
    let moved = ring.show(
      frame, height: height, width: width, placement: .below(focus.window.number), redraw: redraw,
      reorder: reorder, known: placed)
    let panel = CGWindowID(exactly: ring.windowNumber) ?? 0
    updateTracking { $0.finishRender(focus, panel: panel, width: width, moved: moved) }
    guard targetChanged else { return }
    guard let destination else { return highlight.orderOut(nil) }
    let landing = destination.window != nil
    // A tile or projected landing traces the focus ring's band; a Space Bar button keeps
    // its own inset outline.
    let target =
      landing
      ? FocusOutline.ring(around: destination.frame, width: width, primaryHeight: height)
      : ScreenArea.flip(destination.frame, height)
    let placement: RingPanel.Placement
    if let window = destination.window {
      // A projected landing has no destination window yet. Stay behind the dragged outline.
      placement = window == focus.window ? .below(ring.windowNumber) : .above(window.number)
    } else {
      placement = .spaceBar
    }
    highlight.drawing.isLanding = landing
    highlight.show(
      target, height: height, width: landing ? width : dropWidth, placement: placement,
      redraw: true, known: highlight.placed)
  }
}

/// The solid outline sits immediately behind its window, including during a move. The
/// dashed drop indicator sits above the destination. Neither panel can take a click or focus.
private final class RingPanel: NSWindow {
  enum Placement: Equatable {
    case below(Int)
    case above(Int)
    case spaceBar
  }

  let drawing = RingView()
  private var placement: Placement?
  /// Where `show` last put this panel. Trustworthy only for a panel nothing else moves.
  private(set) var placed: CGPoint?

  override func orderOut(_ sender: Any?) {
    placed = nil
    super.orderOut(sender)
  }

  init(preview: Bool = false) {
    super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    isReleasedWhenClosed = false
    isExcludedFromWindowsMenu = true
    animationBehavior = .none
    setAccessibilityElement(false)
    drawing.isPreview = preview
    contentView = drawing
  }

  /// `known` is where the caller proved this panel already sits, never an AppKit-read origin.
  /// Returns whether the panel was moved.
  @discardableResult
  func show(
    _ target: CGRect, height: CGFloat, width: CGFloat, placement: Placement, redraw: Bool,
    reorder: Bool = false, known: CGPoint? = nil
  ) -> Bool {
    drawing.width = width
    let origin = CGPoint(x: target.minX, y: height - target.maxY)
    var moved = true
    if frame.size != target.size {
      setFrame(target, display: false)
      drawing.needsDisplay = true
    } else if isVisible, known == origin {
      moved = false
    } else if !WindowGeometry.moveOverlay(CGWindowID(exactly: windowNumber) ?? 0, to: origin) {
      setFrameOrigin(target.origin)
    }
    placed = origin
    if redraw { drawing.needsDisplay = true }
    guard reorder || !isVisible || self.placement != placement else { return moved }
    self.placement = placement
    level = placement == .spaceBar ? .floating : .normal
    switch placement {
    case .below(let number):
      order(.below, relativeTo: number)
    case .above(let number):
      order(.above, relativeTo: number)
    case .spaceBar:
      orderFrontRegardless()
    }
    return moved
  }
}

private final class RingView: NSView {
  override var isFlipped: Bool { true }
  var corners: [CGFloat] = [6, 6, 6, 6] {
    didSet { if corners != oldValue { needsDisplay = true } }
  }
  var width: CGFloat = 2
  var color: NSColor?
  var isPreview = false
  /// A preview that traces the focus ring's band instead of sitting inside its frame.
  var isLanding = false

  private func contour(in rect: CGRect, outset: CGFloat) -> CGPath {
    func corner(_ index: Int) -> CGFloat {
      corners[index] == 0 ? 0 : max(0, corners[index] + outset)
    }
    let radii = RectangleCornerRadii(
      topLeading: corner(0), bottomLeading: corner(3), bottomTrailing: corner(2),
      topTrailing: corner(1))
    return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect).cgPath
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    context.clear(dirtyRect)
    let accent = NSColor.controlAccentColor
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    if isPreview {
      let path =
        isLanding
        ? contour(
          in: bounds.insetBy(dx: width / 2, dy: width / 2),
          outset: FocusOutline.centerOutset(width: width))
        : contour(in: bounds.insetBy(dx: width, dy: width), outset: -width)
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
        context.addPath(path)
        context.setFillColor(accent.withAlphaComponent(contrast ? 0.24 : 0.14).cgColor)
        context.fillPath()
      }
      context.addPath(path)
      context.setLineDash(phase: 0, lengths: [7, 4])
      context.setLineWidth(width)
      context.setStrokeColor(accent.cgColor)
      context.strokePath()
      return
    }
    // Cut out the entire window plus clearance instead of centering a stroke on its edge.
    let outside = width + FocusOutline.clearance
    context.addPath(contour(in: bounds, outset: outside))
    let inside = bounds.insetBy(dx: width, dy: width)
    context.addPath(contour(in: inside, outset: FocusOutline.clearance))
    context.setFillColor((color ?? accent).cgColor)
    context.fillPath(using: .evenOdd)
    if contrast {
      context.addPath(contour(in: bounds.insetBy(dx: 0.5, dy: 0.5), outset: outside - 0.5))
      context.setStrokeColor(NSColor.labelColor.cgColor)
      context.setLineWidth(1)
      context.strokePath()
    }
  }
}
