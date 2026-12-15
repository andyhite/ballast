import AppKit
import BallastCore
import QuartzCore
import Synchronization

/// One click-through surface clips every proxy to the switching display. The window
/// server animates the strip while AX parks and restores the real windows underneath.
@MainActor
final class SlideOverlay {
  private var panel: NSPanel?
  private nonisolated let capture = Atomic<Bool>(false)
  nonisolated var captureEnabled: Bool { capture.load(ordering: .acquiring) }

  func setCaptureEnabled(_ enabled: Bool) {
    capture.store(enabled, ordering: .releasing)
    if !enabled { cancel() }
  }

  func cancel() {
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }

  func show(_ screen: ScreenArea, proxies: [WindowSlide.Proxy], images: [WindowID: CGImage]) {
    cancel()
    guard !proxies.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      let height = NSScreen.screens.first?.frame.height
    else { return }
    let top = screen.bar?.maxY ?? screen.visible.minY
    let area = CGRect(
      x: screen.visible.minX, y: top, width: screen.visible.width,
      height: screen.visible.maxY - top)
    let panel = NSPanel(
      contentRect: ScreenArea.flip(area, height), styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.level = .floating
    panel.ignoresMouseEvents = true
    panel.hasShadow = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.isExcludedFromWindowsMenu = true
    panel.setAccessibilityElement(false)
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    panel.animationBehavior = .none
    let backdrop = NSVisualEffectView(frame: CGRect(origin: .zero, size: area.size))
    backdrop.material = .underWindowBackground
    backdrop.blendingMode = .behindWindow
    backdrop.state = .active
    let canvas = NSView(frame: backdrop.bounds)
    canvas.wantsLayer = true
    backdrop.addSubview(canvas)
    panel.contentView = backdrop
    guard let root = canvas.layer else { return }
    root.masksToBounds = true
    self.panel = panel
    let duration = 0.2
    let timing = CAMediaTimingFunction(name: .easeOut)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for proxy in proxies {
      let id = proxy.start.window
      let frame = proxy.start.frame
      let layer = CALayer()
      layer.frame = CGRect(
        x: frame.minX - area.minX, y: area.maxY - frame.maxY,
        width: frame.width, height: frame.height)
      layer.cornerRadius = 12
      layer.cornerCurve = .continuous
      layer.masksToBounds = true
      if captureEnabled, let image = images[id] {
        layer.contents = image
        layer.contentsGravity = .resizeAspectFill
      } else {
        plate(layer, for: id)
      }
      root.addSublayer(layer)
      let motion = CABasicAnimation(keyPath: "position")
      motion.fromValue = layer.position
      layer.position.x += proxy.end.x - frame.minX
      layer.position.y -= proxy.end.y - frame.minY
      motion.toValue = layer.position
      motion.duration = duration
      motion.timingFunction = timing
      layer.add(motion, forKey: "slide")
    }
    panel.orderFrontRegardless()
    panel.displayIfNeeded()
    CATransaction.commit()
    CATransaction.flush()
    // A late dismissal must never take down the next switch's panel.
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self, weak panel] in
      if self?.panel === panel { self?.cancel() }
    }
  }

  private func plate(_ layer: CALayer, for id: WindowID) {
    let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    let fill = NSColor.windowBackgroundColor.withAlphaComponent(solid ? 1 : 0.84)
    layer.backgroundColor = fill.cgColor
    layer.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 2 : 1
    layer.borderColor = NSColor.separatorColor.cgColor
    let app = NSRunningApplication(processIdentifier: id.pid)
    let image = app?.icon ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
    let side = min(96, min(layer.bounds.width, layer.bounds.height) * 0.35)
    let icon = CALayer()
    icon.bounds = CGRect(x: 0, y: 0, width: side, height: side)
    icon.position = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
    icon.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    icon.contentsGravity = .resizeAspect
    layer.addSublayer(icon)
  }
}
