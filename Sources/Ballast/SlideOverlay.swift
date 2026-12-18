import AppKit
import BallastCore
import QuartzCore
import SwiftUI
import Synchronization
import os

/// One click-through surface clips every proxy to the switching display. The window
/// server animates the strip while AX parks and restores the real windows underneath.
@MainActor
final class SlideOverlay {
  nonisolated static let duration = 0.2
  var onSpaceSlide: ((SpaceID) -> Void)?

  private var panel: NSPanel?
  private var displayed = 0
  private(set) var plates: [CALayer] = []
  private nonisolated let flight = Mutex<
    (proxies: [WindowSlide.Proxy], began: CFTimeInterval, images: WindowSnapshots?)?
  >(nil)
  private var requested = 0
  private let log = Logger(subsystem: AppIdentity.bundleIdentifier, category: "snapshots")
  private nonisolated let capture = Atomic<Bool>(false)
  nonisolated var captureEnabled: Bool { capture.load(ordering: .acquiring) }

  func setCaptureEnabled(_ enabled: Bool) {
    capture.store(enabled, ordering: .releasing)
    if !enabled { cancel() }
  }

  nonisolated func revalidateSnapshots(_ pid: Int32, target: (WindowID) -> WindowID?) {
    flight.withLock { $0?.images }?.revalidate(pid, target: target)
  }

  private nonisolated func endFlight() {
    flight.withLock {
      $0?.images?.cancel()
      $0 = nil
    }
  }

  nonisolated func requestCancel() {
    // The worker can start planning another slide before the panel is ordered out.
    endFlight()
    DispatchQueue.main.async {
      if self.flight.withLock({ $0 == nil }) { self.cancel() }
    }
  }

  func cancel() {
    endFlight()
    if requested > 0 {
      log.info("Slide used \(self.displayed) of \(self.requested) window snapshots")
    }
    requested = 0
    plates = []
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }

  /// Where each proxy is drawn right now, in screen coordinates. A slide that interrupts this
  /// one starts from these, so the strip continues from where it is instead of jumping.
  nonisolated func presented(at now: CFTimeInterval = CACurrentMediaTime()) -> [WindowID: CGRect] {
    guard let slide = flight.withLock({ $0 }) else { return [:] }
    let elapsed = (now - slide.began) / Self.duration
    guard elapsed < 1 else { return [:] }
    // Both CA animations use easeOut, so the screen-space origin and size follow it too.
    let t = UnitCurve.easeOut.value(at: max(0, elapsed))
    var result = [WindowID: CGRect](minimumCapacity: slide.proxies.count)
    for proxy in slide.proxies {
      let a = proxy.start.frame
      let b = proxy.end
      result[proxy.start.window] = CGRect(
        x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
        width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }
    return result
  }

  /// The worker must not make its first AX write until AppKit has flushed the mask.
  nonisolated func install(
    _ slide: WindowSlide, from before: [WindowFrame], to after: [WindowFrame],
    reservedTop: CGFloat, destination: SpaceID?, snapshots: Bool, target: (WindowID) -> WindowID?,
    source: WindowSnapshots.Source = .system, reduceMotion: Bool? = nil
  ) {
    let seen = presented()
    let proxies = slide.proxies(from: before, to: after, continuing: seen)
    let images =
      snapshots && captureEnabled
      ? WindowSnapshots(proxies.prefix(WindowSnapshots.maxWindows).map(\.start), target: target)
      : nil
    let trace = InteractionTrace.current
    let installed: WindowSnapshots? = DispatchQueue.main.sync {
      // A busy main queue can consume a large part of the interrupted slide.
      let current =
        seen.isEmpty ? proxies : slide.proxies(from: before, to: after, continuing: presented())
      InteractionTrace.interval(.overlay, using: trace) {
        show(
          slide.screen, reservedTop: reservedTop, proxies: current, images: images,
          destination: destination,
          reduceMotion: reduceMotion ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      }
      return flight.withLock { $0?.images }
    }
    installed?.start(using: source)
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
    let snapshots = captureEnabled ? images : nil
    displayed = 0
    requested = snapshots == nil ? 0 : proxies.count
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
      plate(layer, for: id)
      snapshots?.whenReady(id) { [weak self, weak layer, weak snapshots] image in
        guard let self, let layer, let snapshots, self.captureEnabled,
          let active = self.flight.withLock({ $0 }), active.images === snapshots,
          CACurrentMediaTime() - active.began < Self.duration
        else { return }
        // Only replace the plate's contents. Keep its in-flight position animation.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayers = nil
        layer.backgroundColor = nil
        layer.borderWidth = 0
        layer.contents = image
        layer.contentsGravity = .resizeAspectFill
        self.displayed += 1
        CATransaction.commit()
      }
      root.addSublayer(layer)
      plates.append(layer)
    }
    snapshots?.discardUninstalledWindows()
    let began = CACurrentMediaTime()
    for (proxy, layer) in zip(proxies, plates) {
      let end = proxy.end
      let to = CGRect(
        x: end.minX - area.minX, y: area.maxY - end.maxY, width: end.width, height: end.height)
      let motion = CABasicAnimation(keyPath: "position")
      motion.beginTime = began
      motion.fromValue = layer.position
      motion.toValue = CGPoint(x: to.midX, y: to.midY)
      motion.duration = Self.duration
      motion.timingFunction = timing
      let resize = CABasicAnimation(keyPath: "bounds.size")
      resize.beginTime = began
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
    InteractionTrace.current?.feedback()
    flight.withLock { $0 = (proxies, began, snapshots) }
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
