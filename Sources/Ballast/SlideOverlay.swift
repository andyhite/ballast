import AppKit
import BallastCore
import QuartzCore
import Synchronization
import os

/// One click-through surface clips every proxy to the switching display. The window
/// server animates the strip while AX parks and restores the real windows underneath.
@MainActor
final class SlideOverlay {
  static let duration = 0.2
  var onSpaceSlide: ((SpaceID) -> Void)?

  private var panel: NSPanel?
  private var snapshots: WindowSnapshots?
  private var displayed = 0
  /// Each proxy's layer and the area they sit in, to read back where they are drawn.
  private(set) var plates: [(window: WindowID, layer: CALayer)] = []
  private var plateArea = CGRect.zero
  private var requested = 0
  private let log = Logger(subsystem: AppIdentity.bundleIdentifier, category: "snapshots")
  private nonisolated let capture = Atomic<Bool>(false)
  nonisolated var captureEnabled: Bool { capture.load(ordering: .acquiring) }

  func setCaptureEnabled(_ enabled: Bool) {
    capture.store(enabled, ordering: .releasing)
    if !enabled { cancel() }
  }

  func cancel() {
    if snapshots != nil {
      log.info("Slide used \(self.displayed) of \(self.requested) window snapshots")
    }
    snapshots = nil
    plates = []
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }

  /// Where each proxy is drawn right now, in screen coordinates. A slide that interrupts this
  /// one starts from these, so the strip continues from where it is instead of jumping.
  func presented() -> [WindowID: CGRect] {
    var result: [WindowID: CGRect] = [:]
    for (window, layer) in plates {
      let f = (layer.presentation() ?? layer).frame
      result[window] = CGRect(
        x: f.minX + plateArea.minX, y: plateArea.maxY - f.maxY, width: f.width, height: f.height)
    }
    return result
  }

  func show(
    _ screen: ScreenArea, reservedTop: CGFloat, proxies: [WindowSlide.Proxy],
    images: WindowSnapshots?,
    destination: SpaceID?,
    reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  ) {
    cancel()
    guard !proxies.isEmpty, !reduceMotion,
      let height = NSScreen.screens.first?.frame.height
    else { return }
    let top = screen.visible.minY + reservedTop
    let area = CGRect(
      x: screen.visible.minX, y: top, width: screen.visible.width,
      height: screen.visible.maxY - top)
    let panel = makePanel(area, height: height)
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
    plateArea = area
    snapshots = captureEnabled ? images : nil
    displayed = 0
    requested = proxies.count
    let timing = CAMediaTimingFunction(name: .easeOut)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for proxy in proxies {
      let id = proxy.start.window
      let frame = proxy.start.frame
      let layer = roundedLayer(
        CGRect(
          x: frame.minX - area.minX, y: area.maxY - frame.maxY,
          width: frame.width, height: frame.height))
      let image = snapshots?.image(for: id) { [weak self, weak layer] image in
        guard let self, let layer, self.captureEnabled else { return }
        // Only replace the plate's contents. Keep its in-flight position animation.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayers = nil
        layer.backgroundColor = nil
        layer.borderWidth = 0
        self.display(image, on: layer)
        CATransaction.commit()
      }
      if let image {
        display(image, on: layer)
      } else {
        plate(layer, for: id)
      }
      root.addSublayer(layer)
      plates.append((id, layer))
      let end = proxy.end
      let to = CGRect(
        x: end.minX - area.minX, y: area.maxY - end.maxY, width: end.width, height: end.height)
      let motion = CABasicAnimation(keyPath: "position")
      motion.fromValue = layer.position
      motion.toValue = CGPoint(x: to.midX, y: to.midY)
      motion.duration = Self.duration
      motion.timingFunction = timing
      let resize = CABasicAnimation(keyPath: "bounds.size")
      resize.fromValue = layer.bounds.size
      resize.toValue = to.size
      resize.duration = Self.duration
      resize.timingFunction = timing
      layer.position = CGPoint(x: to.midX, y: to.midY)
      layer.bounds.size = to.size
      layer.add(motion, forKey: "slide")
      layer.add(resize, forKey: "resize")
    }
    if let destination { onSpaceSlide?(destination) }
    if ordersPanels { panel.orderFrontRegardless() }
    panel.displayIfNeeded()
    CATransaction.commit()
    CATransaction.flush()
    // A late dismissal must never take down the next switch's panel.
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration) { [weak self, weak panel] in
      if self?.panel === panel { self?.cancel() }
    }
  }

  /// Independent of slides: `cancel()`, the slide timer and capture changes never touch it.
  private(set) var sourcePanel: NSPanel?
  private(set) var sourcePlate: CALayer?
  private var source: WindowFrame?

  /// Tests pass false so panels render offscreen and are never ordered onscreen.
  private let ordersPanels: Bool
  init(ordersPanels: Bool = true) { self.ordersPanels = ordersPanels }

  private func makePanel(_ frame: CGRect, height: CGFloat) -> NSPanel {
    let panel = NSPanel(
      contentRect: ScreenArea.flip(frame, height), styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    panel.hasShadow = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.isExcludedFromWindowsMenu = true
    panel.setAccessibilityElement(false)
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    panel.animationBehavior = .none
    return panel
  }

  private func roundedLayer(_ frame: CGRect) -> CALayer {
    let layer = CALayer()
    layer.frame = frame
    layer.cornerRadius = 12
    layer.cornerCurve = .continuous
    layer.masksToBounds = true
    return layer
  }

  /// Shows a static plate at the exact frame of the comparison source, or removes it for nil.
  func setReservedSource(_ source: WindowFrame?) {
    guard source != self.source else { return }
    sourcePanel?.orderOut(nil)
    sourcePanel?.contentView = nil
    sourcePanel = nil
    sourcePlate = nil
    self.source = source
    guard let source, let height = NSScreen.screens.first?.frame.height else {
      self.source = nil
      return
    }
    let size = source.frame.size
    let panel = makePanel(source.frame, height: height)
    let view = NSView(frame: CGRect(origin: .zero, size: size))
    view.wantsLayer = true
    let layer = roundedLayer(view.bounds)
    plate(layer, for: source.window)
    view.layer?.addSublayer(layer)
    panel.contentView = view
    sourcePanel = panel
    sourcePlate = layer
    if ordersPanels { panel.orderFrontRegardless() }
  }

  private func display(_ image: CGImage, on layer: CALayer) {
    layer.contents = image
    layer.contentsGravity = .resizeAspectFill
    displayed += 1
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
