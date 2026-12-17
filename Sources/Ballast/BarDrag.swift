import AppKit
import BallastCore
import SwiftUI

/// One App Bar gesture. Cancellation is terminal even if SwiftUI sends more drag events.
@MainActor @Observable
final class BarDrag {
  let window: WindowSummary
  private let state: ObserverState
  private let buttons: [SpaceID: CGRect]
  private let bar: CGRect
  private let available: CGRect
  private let scale: CGFloat
  private let dwell: Duration
  private let load: @MainActor (BarPlacement) async -> SpaceMiniature?
  private let ordersPanels: Bool
  @ObservationIgnored private var monitors: [Any] = []
  private(set) var cancelled = false
  @ObservationIgnored private(set) var pending: Task<Void, Never>?
  private(set) var destination: SpaceID?
  @ObservationIgnored private(set) var panel: NSPanel?
  @ObservationIgnored private var preview: (BarPlacement, SpaceMiniature, BarDropGeometry)?
  /// Option-drag: the gesture can only group onto an eligible same-Space icon, never reorder
  /// or send, so releasing anywhere else does nothing.
  let grouping: Bool
  let eligible: Set<WindowID>
  private(set) var groupTarget: WindowID?
  @ObservationIgnored private let icons: [WindowID: CGRect]
  @ObservationIgnored private var highlight: (target: SpaceMiniature.Target, drop: SpaceDrop)?

  init(
    window: WindowSummary, state: ObserverState, buttons: [SpaceID: CGRect],
    bar: CGRect, visible: CGRect, scale: CGFloat, ordersPanels: Bool = true,
    grouping: Bool = false, icons: [WindowID: CGRect] = [:],
    dwell: Duration = .milliseconds(400),
    load: @escaping @MainActor (BarPlacement) async -> SpaceMiniature?
  ) {
    self.window = window
    self.state = state
    self.buttons = buttons
    self.bar = bar
    self.scale = scale
    self.ordersPanels = ordersPanels
    self.dwell = dwell
    self.load = load
    self.grouping = grouping
    self.icons = icons
    eligible = grouping ? Set(state.groupTargets(for: window).map(\.id)) : []
    // DragGesture and the buttons are relative to the top of the hosting panel, including
    // the extra slide canvas above an auto-hidden bar. AppKit screen coordinates grow up.
    available = CGRect(
      x: visible.minX - bar.minX, y: bar.height, width: visible.width,
      height: max(0, bar.minY - visible.minY))
    if ordersPanels { watchForInterruption() }
  }

  private func watchForInterruption() {
    let events: NSEvent.EventTypeMask = [.keyDown, .rightMouseDown, .leftMouseDown, .leftMouseUp]
    if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: Self.monitor(self)) {
      monitors.append(local)
    }
    // The bar is nonactivating: Escape can be delivered to the frontmost app instead.
    if let global = NSEvent.addGlobalMonitorForEvents(
      matching: events,
      handler: { [weak self] event in self?.interrupt(event) })
    {
      monitors.append(global)
    }
  }

  /// The local monitor's handler. A drag that is gone or cancelled passes every event on.
  static func monitor(_ drag: BarDrag) -> (NSEvent) -> NSEvent? {
    { [weak drag] event in
      guard let drag, !drag.cancelled else { return event }
      if event.type == .leftMouseUp {
        // Let SwiftUI finish the drop first. A lost gesture may never call onEnded.
        DispatchQueue.main.async { [weak drag] in drag?.cancel() }
      } else {
        drag.interrupt(event)
      }
      return event.type == .keyDown && event.keyCode == 53 ? nil : event
    }
  }

  func interrupt(_ event: NSEvent) {
    if event.type != .keyDown || event.keyCode == 53 { cancel() }
  }

  func validate(_ current: ObserverState) {
    guard !cancelled else { return }
    for id in [window.space, destination].compactMap({ $0 }) {
      let previous = state.spaces.first { $0.id == id }
      guard previous == current.spaces.first(where: { $0.id == id }),
        state.windows.lazy.filter({ $0.space == id }).elementsEqual(
          current.windows.lazy.filter { $0.space == id },
          by: {
            $0.id == $1.id && $0.name == $1.name && $0.listed == $1.listed
              && $0.floating == $1.floating && $0.stack == $1.stack && $0.inLayout == $1.inLayout
              && (!self.grouping || $0.active == $1.active)
          })
      else { return cancel() }
    }
  }

  func cancel() {
    guard !cancelled else { return }
    cancelled = true
    groupTarget = nil
    clearDestination()
    for monitor in monitors { NSEvent.removeMonitor(monitor) }
    monitors.removeAll()
  }

  private func clearDestination() {
    pending?.cancel()
    pending = nil
    destination = nil
    preview = nil
    highlight = nil
    panel?.orderOut(nil)
    panel = nil
  }

  private func inStrip(_ point: CGPoint) -> Bool {
    CGRect(
      x: 0, y: bar.height - ScreenArea.barHeight, width: bar.width, height: ScreenArea.barHeight
    ).contains(point)
  }

  private func button(at point: CGPoint) -> SpaceID? {
    buttons.first { $0.value.contains(point) }?.key
  }

  func move(to point: CGPoint) {
    guard !cancelled else { return }
    if grouping {
      groupTarget = eligibleIcon(at: point)
      return
    }
    let over = button(at: point)
    if let (_, miniature, geometry) = preview, let destination, let button = buttons[destination] {
      if over == destination { return show(.append) }
      if geometry.frame.contains(point) {
        return show(geometry.target(at: point, miniature: miniature))
      }
      // Bridge the bottom padding of the Space button and the gap to the card.
      if over == nil, point.y >= button.midY, point.y < geometry.frame.minY,
        point.x >= geometry.frame.minX, point.x < geometry.frame.maxX
      {
        return show(nil)
      }
    }
    guard inStrip(point) else { return cancel() }
    let next = BallastCore.AppBar.sendTarget(over: over, from: window.space)
    guard next != destination else { return }
    clearDestination()
    guard let next, let space = state.spaces.first(where: { $0.id == next }),
      let button = buttons[next]
    else { return }
    destination = next
    guard let geometry = BarDropGeometry(button: button, available: available, scale: scale) else {
      return
    }
    let placement = BarPlacement(window: window, space: space, state: state)
    pending = Task { [weak self, dwell, load] in
      try? await Task.sleep(for: dwell)
      guard !Task.isCancelled else { return }
      let miniature = await load(placement)
      guard !Task.isCancelled, let self else { return }
      guard let miniature else { return cancel() }
      preview = (placement, miniature, geometry)
      show(.append)
    }
  }

  private func show(_ target: SpaceMiniature.Target?) {
    guard let (placement, miniature, geometry) = preview,
      panel == nil || highlight?.target != target
    else { return }
    highlight = nil
    var caption = "Choose a tile or append"
    var projected: [WindowFrame]?
    if let target {
      if let drop = placement.drop(target, in: miniature) {
        highlight = (target, drop)
        caption = placement.caption(target)
        projected = drop.projection
      } else {
        caption = "Unavailable — choose another position"
      }
    }
    let card = BarDropCard(
      geometry: geometry, space: placement.space.name, original: miniature.preview,
      projected: projected, dragged: window.id, target: highlight?.target, caption: caption)
    if let host = panel?.contentView as? NSHostingView<BarDropCard> {
      host.rootView = card
      return
    }
    let frame = ScreenArea.flip(geometry.frame, bar.maxY).offsetBy(dx: bar.minX, dy: 0)
    let panel = NSPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    panel.isExcludedFromWindowsMenu = true
    panel.animationBehavior = .none
    panel.isOpaque = false
    panel.backgroundColor = .clear
    let host = NSHostingView(rootView: card)
    host.sizingOptions = []
    panel.contentView = host
    self.panel = panel
    if ordersPanels { panel.orderFrontRegardless() }
  }

  private func eligibleIcon(at point: CGPoint) -> WindowID? {
    eligible.first { icons[$0]?.contains(point) == true }
  }

  func release(at point: CGPoint, center: CGFloat?, centers: [CGFloat]) -> WindowAction? {
    guard !cancelled else { return nil }
    defer { cancel() }
    if grouping {
      guard let groupTarget, groupTarget == eligibleIcon(at: point) else { return nil }
      return .groupWindow(window.id, with: groupTarget)
    }
    let over = button(at: point)
    if let (_, miniature, geometry) = preview {
      let target = over == destination ? .append : geometry.target(at: point, miniature: miniature)
      guard let highlight, target == highlight.target else { return nil }
      return .drop(highlight.drop)
    }
    guard inStrip(point),
      let position = state.windows.lazy.filter({ $0.space == self.window.space })
        .enumerated().first(where: { $0.element.id == window.id })?.offset
    else { return nil }
    switch BallastCore.AppBar.drop(
      of: position, from: window.space, over: over, at: center, centers: centers)
    {
    case .send(let space): return .sendWindow(window.id, to: space)
    case .reorder(let position): return .reorder(window.id, to: position)
    case .none: return nil
    }
  }
}
