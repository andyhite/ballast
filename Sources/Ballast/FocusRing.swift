import AppKit
import BallastCore

/// A thin system-accent ring around the focused window. It never takes clicks, focus or a
/// VoiceOver stop, never animates, and stays out of native fullscreen Spaces.
@MainActor
final class FocusRing {
  private let window: NSWindow
  private let ring = RingView()
  /// The outlined window's Accessibility frame, or nil while hidden.
  private var frame: CGRect?

  init() {
    window = NSWindow(
      contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    window.isReleasedWhenClosed = false
    window.isExcludedFromWindowsMenu = true
    window.animationBehavior = .none
    window.setAccessibilityElement(false)
    window.contentView = ring
    let redraw: @Sendable (Notification) -> Void = { [weak self] _ in
      MainActor.assumeIsolated { self?.place() }
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil,
      queue: .main, using: redraw)
    NotificationCenter.default.addObserver(
      forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main,
      using: redraw)
  }

  /// Outlines `frame` (Accessibility coordinates), or hides with nil.
  func show(_ frame: CGRect?) {
    self.frame = frame
    place()
  }

  private func place() {
    guard let frame else { return window.orderOut(nil) }
    // Increase Contrast: a wider ring with a label-coloured edge, readable on any background.
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    ring.contrast = contrast
    let cocoa = FocusOutline.ring(
      around: frame, width: RingView.width(contrast: contrast),
      primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
    window.setFrame(cocoa, display: false)
    ring.needsDisplay = true
    window.orderFrontRegardless()
  }
}

private final class RingView: NSView {
  var contrast = false
  private static let radius: CGFloat = 10

  static func width(contrast: Bool) -> CGFloat { contrast ? 4 : 2 }

  override func draw(_ dirtyRect: NSRect) {
    let width = Self.width(contrast: contrast)
    let ring = NSBezierPath(
      roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2),
      xRadius: Self.radius + width / 2, yRadius: Self.radius + width / 2)
    ring.lineWidth = width
    NSColor.controlAccentColor.setStroke()
    ring.stroke()
    guard contrast else { return }
    let edge = NSBezierPath(
      roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius + width,
      yRadius: Self.radius + width)
    edge.lineWidth = 1
    NSColor.labelColor.setStroke()
    edge.stroke()
  }
}
