import AppKit
import BallastCore
import SwiftUI

/// One nonactivating panel per display. Only auto-hide needs global pointer events.
@MainActor
final class BarHost {
  private var panels: [UInt32: BarPanel] = [:]
  private var localMonitor: Any?
  private var globalMonitor: Any?
  private var menuDepth = 0

  func cancelDrags() {
    for panel in panels.values { panel.presentation.drag?.cancel() }
  }

  func validateDrags(_ state: ObserverState) {
    for panel in panels.values { panel.presentation.drag?.validate(state) }
  }

  func update(_ screens: [ScreenArea], primaryHeight: CGFloat, controller: Controller) {
    cancelDrags()
    let config = controller.config
    let targets = controller.spaceBarTargets
    var frames: [UInt32: CGRect] = [:]
    for screen in screens {
      if let panel = screen.barPanel(autoHide: config.barAutoHide) {
        frames[screen.id] = panel
      }
    }
    for (id, panel) in panels where frames[id] == nil {
      targets.remove(panel.presentation)
      panel.cancelPending()
      panel.close()
      panels[id] = nil
    }
    for (id, bounds) in frames {
      let frame = ScreenArea.flip(bounds, primaryHeight)
      let panel: BarPanel
      if let existing = panels[id] {
        panel = existing
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.presentation.slideDistance = frame.height
        panel.configure(config)
      } else {
        let presentation = BarPresentation(config: config)
        presentation.slideDistance = frame.height
        targets.setOrigin(bounds.origin, for: presentation)
        panel = BarPanel(
          frame: frame, presentation: presentation,
          content: BarView(controller: controller, screen: id, presentation: presentation))
        panels[id] = panel
        panel.configure(config)
        panel.orderFrontRegardless()
      }
      panel.visibilityChanged = { [presentation = panel.presentation] in
        targets.setOrigin(bounds.origin, for: presentation)
      }
      panel.visibilityChanged()
    }
    let monitor = config.barAutoHide && !panels.isEmpty
    if monitor != (localMonitor != nil) { monitorPointer(monitor) }
    if monitor { trackPointer() }
  }

  private func monitorPointer(_ enabled: Bool) {
    let center = NotificationCenter.default
    guard enabled else {
      if let localMonitor { NSEvent.removeMonitor(localMonitor) }
      if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
      localMonitor = nil
      globalMonitor = nil
      center.removeObserver(self)
      menuDepth = 0
      return
    }
    let events: NSEvent.EventTypeMask = [
      .mouseMoved, .leftMouseDragged, .leftMouseUp, .rightMouseUp, .leftMouseDown,
    ]
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
      self?.trackPointer(event)
      return event
    }
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
      self?.trackPointer(event)
    }
    for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification] {
      center.addObserver(self, selector: #selector(menuChanged), name: name, object: nil)
    }
  }

  @objc private func menuChanged(_ note: Notification) {
    menuDepth = max(0, menuDepth + (note.name == NSMenu.didBeginTrackingNotification ? 1 : -1))
    trackPointer()
  }

  private func trackPointer(_ event: NSEvent? = nil) {
    let point = NSEvent.mouseLocation
    for panel in panels.values {
      if event?.type == .leftMouseDown { panel.autoHide.pressed = event?.window === panel }
      if NSEvent.pressedMouseButtons & 1 == 0 { panel.autoHide.pressed = false }
      panel.track(point, menuOpen: menuDepth > 0)
    }
  }
}

/// A borderless panel that never becomes key or main, so clicking a bar leaves typing focus
/// where it was. The controller removes the panels while a native full-screen Space is active.
private final class BarPanel: NSPanel {
  let presentation: BarPresentation
  var visibilityChanged: () -> Void = {}
  var autoHide = BarAutoHide()
  private var delay: Task<Void, Never>?

  init<Content: View>(frame: CGRect, presentation: BarPresentation, content: Content) {
    self.presentation = presentation
    super.init(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    isFloatingPanel = true
    collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    hidesOnDeactivate = false
    becomesKeyOnlyIfNeeded = true
    isMovable = false
    isReleasedWhenClosed = false
    isExcludedFromWindowsMenu = true
    animationBehavior = .none
    hasShadow = false
    isOpaque = false
    backgroundColor = .clear
    let host = FirstClickHostingView(rootView: content)
    // The panel's frame comes from display geometry, never from the content.
    host.sizingOptions = []
    contentView = host
    presentation.panel = self
    presentation.updateHitTesting = { [weak self] in
      guard let self else { return }
      updateHitTesting(NSEvent.mouseLocation, in: barLayout)
    }
  }

  func configure(_ config: Configuration) {
    guard let phase = autoHide.configure(enabled: config.barAutoHide) else { return }
    cancelDelay()
    level =
      config.barAutoHide
      ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) : .floating
    presentation.phase = phase
    ignoresMouseEvents = config.barAutoHide
  }

  func cancelPending() {
    autoHide.cancelPending()
    cancelDelay()
  }

  private func cancelDelay() {
    delay?.cancel()
    delay = nil
  }

  func track(_ point: CGPoint, menuOpen: Bool) {
    let layout = barLayout
    updateHitTesting(point, in: layout)
    guard let effect = autoHide.track(point, menuOpen: menuOpen, in: layout) else { return }
    cancelDelay()
    switch effect {
    case .cancel: break
    case .reveal: show(true)
    case .schedule(let duration):
      delay = Task { [weak self] in
        try? await Task.sleep(for: duration)
        guard !Task.isCancelled, let self, let visible = autoHide.expire() else { return }
        show(visible)
      }
    }
  }

  private var barLayout: BarAutoHide.Layout {
    BarAutoHide.Layout(
      panel: frame, spaces: presentation.spaces, apps: presentation.apps,
      phase: presentation.phase)
  }

  private func show(_ visible: Bool) {
    presentation.transition(show: visible)
    updateHitTesting(NSEvent.mouseLocation, in: barLayout)
    visibilityChanged()
  }

  private func updateHitTesting(_ point: CGPoint, in layout: BarAutoHide.Layout) {
    if let ignore = autoHide.ignoresMouse(at: point, in: layout), ignoresMouseEvents != ignore {
      ignoresMouseEvents = ignore
    }
  }

  // AppKit otherwise constrains the slide's canvas to the bottom of the menu bar.
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// Panel controls act on the first click, without activating Ballast.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Backdrop only under each island, not across the transparent strip between them.
private struct IslandMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = .popover
    view.blendingMode = .behindWindow
    view.state = .active
    view.wantsLayer = true
    view.layer?.cornerRadius = 14
    view.layer?.cornerCurve = .continuous
    view.layer?.masksToBounds = true
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct Island: ViewModifier {
  let strength: Int
  let color: String?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var opaque

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 14)
    let island = content.frame(height: 28).padding(3)
    let base: Color =
      if color == Configuration.accentTint {
        .accentColor
      } else if let color, let custom = NSColor(hex: color) {
        Color(nsColor: custom)
      } else {
        scheme == .dark ? .black : .white
      }
    let tint = base.opacity(Double(strength) / 100)
    if #available(macOS 26, *) {
      island.glassEffect(.regular.tint(strength == 0 ? nil : tint), in: shape)
    } else {
      island
        .background {
          if opaque {
            shape.fill(Color(nsColor: .windowBackgroundColor))
          } else {
            IslandMaterial().overlay { shape.fill(tint) }
          }
        }
        .overlay {
          shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.14), lineWidth: 1)
            .allowsHitTesting(false)
        }
    }
  }
}

/// Keep white text on the focused Space by limiting accent luminance to 5:1 contrast.
private struct BarSelection {
  let fill: Color
  let ink: Color
  let border: Color

  init(accented: Bool, in environment: EnvironmentValues) {
    if accented {
      let color = Color.accentColor.resolve(in: environment)
      let luminance =
        0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
      let scale = 0.16 / max(0.16, luminance)
      fill = Color(
        .sRGBLinear, red: Double(color.linearRed * scale), green: Double(color.linearGreen * scale),
        blue: Double(color.linearBlue * scale))
      ink = .white
    } else {
      let dark = environment.colorScheme == .dark
      fill = Color(white: dark ? 0.8 : 0.28)
      ink = dark ? .black : .white
    }
    border = ink.opacity(environment.colorSchemeContrast == .increased ? 1 : 0.2)
  }
}

// Apply before contextMenu: hover updates on menu commands dismiss open submenus.
struct BarButtonStyle: ButtonStyle {
  @State private var hovered = false

  func makeBody(configuration: Self.Configuration) -> some View {
    configuration.label
      .frame(height: 28)
      .contentShape(.rect)
      .background(
        .primary.opacity(configuration.isPressed ? 0.16 : hovered ? 0.08 : 0),
        in: .rect(cornerRadius: 11)
      )
      .onHover { hovered = $0 }
  }
}

/// Equal halves keep the center seam fixed even if the App Bar is empty.
struct BarView: View {
  let controller: Controller
  let screen: UInt32
  let presentation: BarPresentation

  var body: some View {
    if #available(macOS 26, *) {
      GlassEffectContainer(spacing: 0) { bars }
    } else {
      bars
    }
  }

  private var bars: some View {
    let entries = SpaceBar.entries(
      for: screen, spaces: controller.state.spaces, windows: controller.state.windows)
    let shown = entries.first(where: \.space.shown)?.id
    let windows = controller.state.windows.filter { $0.space == shown }
    let centered = controller.config.barPlacement == .centered
    return HStack(spacing: BarHover.islandSpacing) {
      Color.clear.overlay(alignment: centered ? .trailing : .leading) {
        if !entries.isEmpty {
          HStack(spacing: 2) {
            SpaceBarRow(
              entries: entries, presentation: presentation, controller: controller,
              target: presentation.drag?.destination)
            if let id = controller.state.comparisonID(on: screen) {
              CompareButton { controller.dismissComparison(id) }
            }
          }
          .modifier(Island(strength: controller.barTint, color: controller.barTintColor))
          .modifier(BarMotion(presentation: presentation, region: \.spaces))
        }
      }
      Color.clear.overlay(alignment: centered ? .leading : .trailing) {
        if !windows.isEmpty {
          WindowBar(
            windows: windows, presentation: presentation, state: controller.state,
            perform: controller.perform,
            buttons: { controller.spaceBarTargets.buttons(in: presentation) },
            miniature: controller.miniature,
            rename: controller.renameWindow, clear: controller.clearNickname
          )
          .modifier(Island(strength: controller.barTint, color: controller.barTintColor))
          .modifier(BarMotion(presentation: presentation, region: \.apps))
        }
      }
    }
    .frame(height: ScreenArea.barHeight)
    .frame(maxHeight: .infinity, alignment: .bottom)
    .padding(.horizontal, 8)
    .font(.system(size: 12, weight: .medium))
    .menuStyle(.borderlessButton)
    .controlSize(.small)
  }
}

extension ObserverState {
  func comparisonID(on screen: UInt32) -> UUID? {
    guard let comparison else { return nil }
    switch comparison.phase {
    case .picking(let left, _), .active(let left, _, _):
      return left.screen == screen ? comparison.id : nil
    case .idle, .returning: return nil
    }
  }
}

struct CompareButton: View {
  let close: () -> Void

  var body: some View {
    Button(action: close) {
      HStack(spacing: 6) {
        Text("Compare")
        Image(systemName: "xmark")
      }
      .padding(.horizontal, 9)
    }
    .buttonStyle(BarButtonStyle())
    .fixedSize()
    .accessibilityLabel("End Compare")
    .help("End Compare and return both windows")
  }
}

/// One drop target per Space, including empty Spaces. Window shortcuts live in its menu.
private struct SpaceBarRow: View {
  let entries: [SpaceBarEntry]
  let presentation: BarPresentation
  let controller: Controller
  let target: SpaceID?
  @Namespace private var selection
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.self) private var environment

  var body: some View {
    let destination = controller.slidingTo
    let games = controller.immersive.entries.filter { $0.screen == entries.first?.space.screen }
    let selected =
      entries.first(where: { $0.id == destination })?.id ?? entries.first(where: \.space.shown)?.id
    let focused = destination ?? entries.first(where: \.space.focused)?.id
    let colors = BarSelection(accented: focused == selected, in: environment)
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 2) {
        ForEach(entries) { entry in
          let space = entry.space
          let current = selected == space.id
          let ink: Color = current ? colors.ink : .primary
          Button {
            controller.perform(.showSpace(entry.id))
          } label: {
            HStack(spacing: 6) {
              Miniature(entry: entry, tint: ink)
              Text(space.name)
                .lineLimit(1)
                .frame(maxWidth: 120)
                .foregroundStyle(entry.apps.isEmpty && !current ? Color.secondary : ink)
            }
            .padding(.horizontal, 9)
          }
          .buttonStyle(BarButtonStyle())
          .background {
            if current {
              RoundedRectangle(cornerRadius: 11)
                .fill(colors.fill)
                .strokeBorder(colors.border)
                .matchedGeometryEffect(id: "shown", in: selection)
            }
          }
          .overlay {
            if target == entry.id {
              RoundedRectangle(cornerRadius: 11)
                .strokeBorder(.primary, style: StrokeStyle(lineWidth: 2, dash: [4, 2]))
            }
          }
          .contextMenu { SpaceItems(entry: entry, controller: controller) }
          .help("\(space.name) · \(space.layout.title)\n\(entry.contents)")
          .accessibilityLabel(space.name)
          .accessibilityValue("\(space.layout.title), \(entry.contents)")
          .accessibilityAddTraits(space.shown ? .isSelected : [])
          .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
          } action: {
            controller.spaceBarTargets.place(entry.id, in: presentation, at: $0)
          }
          .onDisappear {
            controller.spaceBarTargets.place(entry.id, in: presentation, at: nil)
          }
        }
        ForEach(games) { game in
          Button {
            controller.showGame(game.id)
          } label: {
            Label(game.name, systemImage: "gamecontroller")
              .lineLimit(1)
              .frame(maxWidth: 140)
              .padding(.horizontal, 9)
          }
          .buttonStyle(BarButtonStyle())
          .help("Return to \(game.name)")
        }
      }
      .fixedSize()
      .animation(reduceMotion ? nil : .easeOut(duration: SlideOverlay.duration), value: selected)
      Menu("Spaces") {
        ForEach(entries) { entry in
          SpaceMenu(entry: entry, controller: controller)
        }
        ForEach(games) { game in
          Button(game.name) { controller.showGame(game.id) }
        }
      }
      .fixedSize()
      .accessibilityLabel("Spaces")
    }
  }
}

private struct Miniature: View {
  let entry: SpaceBarEntry
  let tint: Color

  var body: some View {
    let active = entry.apps.lazy.flatMap(\.windows).first(where: \.window.active)?.id
    Canvas { context, size in
      if entry.space.preview.isEmpty {
        let outline = Path(
          roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1), cornerRadius: 3)
        context.stroke(
          outline, with: .color(tint.opacity(0.6)),
          style: StrokeStyle(lineWidth: 1, dash: entry.apps.isEmpty ? [3, 2] : []))
      }
      for tile in entry.space.preview {
        let frame = tile.frame.applying(
          CGAffineTransform(scaleX: size.width, y: size.height))
        let rect = frame.insetBy(dx: min(0.8, frame.width / 4), dy: min(0.8, frame.height / 4))
        let tileColor = tint.opacity(tile.window == active ? 1 : 0.45)
        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(tileColor))
      }
    }
    .frame(width: 26, height: 17)
    .accessibilityHidden(true)
  }
}

/// One Space as a submenu: Show, every window by label, then Layout and Save to This Setup.
/// The crowded Space Bar and the menu bar's Spaces menu both use it.
struct SpaceMenu: View {
  let entry: SpaceBarEntry
  let controller: Controller

  var body: some View {
    Menu("\(entry.space.shown ? "✓ " : "")\(entry.space.name)") {
      Button("Show \(entry.space.name)") { controller.perform(.showSpace(entry.id)) }
      Divider()
      SpaceItems(entry: entry, controller: controller)
    }
    .accessibilityValue(entry.contents)
  }
}

/// Window shortcuts, layout choice and Save to This Setup, shared with the Space submenu.
private struct SpaceItems: View {
  let entry: SpaceBarEntry
  let controller: Controller

  private var space: SpaceSummary { entry.space }

  var body: some View {
    if entry.apps.isEmpty {
      Text("No windows")
    }
    ForEach(entry.apps) { group in
      ForEach(group.windows) { item in
        WindowItem(item: item) { controller.perform(.focusWindow($0)) }
      }
    }
    Divider()
    Menu("Layout") {
      ForEach(LayoutName.all, id: \.self) { layout in
        Button("\(space.layout == layout ? "✓ " : "")\(layout.title)") {
          controller.perform(.setLayout(layout, for: space.id))
        }
      }
    }
    if controller.hasUnsavedChanges(of: space.id) {
      Button("Save to This Setup") { controller.perform(.saveLayout(space.id)) }
    }
  }
}

/// One window in a menu, by its label; its Space's focus target is checked.
private struct WindowItem: View {
  let item: BarWindow
  let focus: (WindowID) -> Void

  var body: some View {
    Button {
      focus(item.id)
    } label: {
      Label {
        Text("\(item.window.active ? "✓ " : "")\(WindowSummary.menuText(item.label))")
      } icon: {
        AppIcon(window: item.window.name?.target ?? item.window.id)
      }
    }
    .help(item.label)
    .accessibilityLabel(item.label)
    .accessibilityValue(item.window.stackDescription ?? "")
    .accessibilityAddTraits(item.window.active ? .isSelected : [])
  }
}

struct WindowNameCommands: View {
  let window: WindowSummary
  let rename: (WindowSummary) -> Void
  let clear: (WindowSummary) -> Void

  var body: some View {
    Button("Rename Window…", systemImage: "pencil") { rename(window) }
    if window.name?.nickname != nil {
      Button("Clear Nickname", systemImage: "xmark.circle") { clear(window) }
    }
  }
}

/// Keep Space order, including floats and windows the layout hid. Stack Group members stay
/// individual icons, joined by one plate. On crowded displays discard the fixed title slot
/// first, then fall back to a menu.
struct WindowBar: View {
  let windows: [WindowSummary]
  let presentation: BarPresentation
  let state: ObserverState
  let perform: (WindowAction) -> Void
  let buttons: () -> [SpaceID: CGRect]
  let miniature: @MainActor (BarPlacement) async -> SpaceMiniature?
  let rename: (WindowSummary) -> Void
  let clear: (WindowSummary) -> Void
  @State private var frames: [WindowID: CGRect] = [:]
  @GestureState private var drag: (id: WindowID, offset: CGFloat)?
  @Environment(\.self) private var environment
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let labels = BallastCore.AppBar.labels(windows)
    ViewThatFits(in: .horizontal) {
      items(labels, named: true)
      items(labels, named: false)
      Menu("Windows") {
        ForEach(Array(windows.enumerated()), id: \.element.id) { i, window in
          let detail = BallastCore.AppBar.detail(window, label: labels[i])
          let status = AnchorStatus(window)
          let help = status?.detail(detail) ?? detail
          Button {
            perform(.focusWindow(window.id))
          } label: {
            Label {
              let prefix = (window.active ? "✓ " : "") + (status?.mark ?? "")
              Text(prefix + WindowSummary.menuText(detail))
            } icon: {
              AppIcon(window: window.name?.target ?? window.id)
            }
          }
          .help(help)
          .accessibilityLabel(help)
          .accessibilityAddTraits(window.active ? .isSelected : [])
        }
        Divider()
        Menu("Anchor") {
          ForEach(Array(windows.enumerated()), id: \.element.id) { i, window in
            Menu(WindowSummary.menuText(labels[i])) {
              AnchorCommands(window: window, perform: perform)
            }
          }
        }
        Menu("Place in Space") {
          ForEach(Array(windows.enumerated()), id: \.element.id) { i, window in
            Menu(WindowSummary.menuText(labels[i])) { placement(window) }
          }
        }
        if let space = windows.first?.space {
          let availability = StackAvailability(state, in: space)
          if windows.contains(where: availability.offersCommands) {
            Menu("Stack Groups") {
              ForEach(Array(windows.enumerated()), id: \.element.id) { i, window in
                if availability.offersCommands(for: window) {
                  Menu(WindowSummary.menuText(labels[i])) {
                    StackCommands(window: window, state: state, perform: perform)
                  }
                }
              }
            }
          }
        }
        Menu("Rename Window…") { nameTargets(labels, clearing: false) }
        if windows.contains(where: { $0.name?.nickname != nil }) {
          Menu("Clear Nickname") { nameTargets(labels, clearing: true) }
        }
      }
      .fixedSize()
      .accessibilityLabel("Windows")
    }
    .onChange(of: drag?.id) {
      if drag == nil { presentation.endDrag() }
    }
    .onDisappear { presentation.endDrag() }
  }

  private func placement(_ window: WindowSummary) -> some View {
    BarPlacementMenu(window: window, state: state, miniature: miniature, perform: perform)
  }

  private func nameTargets(_ labels: [String], clearing: Bool) -> some View {
    ForEach(Array(windows.enumerated()), id: \.element.id) { i, window in
      if !clearing || window.name?.nickname != nil {
        let detail = BallastCore.AppBar.detail(window, label: labels[i])
        Button(WindowSummary.menuText(detail)) {
          if clearing { clear(window) } else { rename(window) }
        }
        .help(detail)
        .accessibilityLabel(detail)
      }
    }
  }

  private func joined(_ a: Int, _ b: Int) -> Bool {
    windows.indices.contains(a) && windows.indices.contains(b)
      && windows[a].stack?.members.first == windows[b].stack?.members.first
      && windows[a].stack != nil
  }

  private func items(_ labels: [String], named: Bool) -> some View {
    let colors = BarSelection(accented: false, in: environment)
    return HStack(spacing: 0) {
      ForEach(Array(windows.enumerated()), id: \.element.id) { i, window in
        let detail = BallastCore.AppBar.detail(window, label: labels[i])
        let status = AnchorStatus(window)
        let help = status?.detail(detail) ?? detail
        let before = joined(i - 1, i)
        let after = joined(i, i + 1)
        Button {
          perform(.focusWindow(window.id))
        } label: {
          HStack(spacing: 6) {
            AppIcon(window: window.name?.target ?? window.id)
              .foregroundStyle(window.active ? colors.ink : .primary)
              .overlay(alignment: .topTrailing) {
                if let status {
                  AnchorMark(warning: status.warning)
                    .offset(x: 5, y: -4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
              }
              .overlay(alignment: .bottomTrailing) {
                if BallastCore.AppBar.overflowNote(window) != nil {
                  Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 9))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .orange)
                    .offset(x: 3, y: 3)
                }
              }
            if named && window.active {
              Text(labels[i])
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 112, alignment: .leading)
                .fontWeight(.semibold)
                .foregroundStyle(colors.ink)
            }
          }
          .padding(.horizontal, 7)
        }
        .buttonStyle(BarButtonStyle())
        .background {
          if let stack = window.stack {
            let r = 11.0
            UnevenRoundedRectangle(
              topLeadingRadius: before ? 0 : r, bottomLeadingRadius: before ? 0 : r,
              bottomTrailingRadius: after ? 0 : r, topTrailingRadius: after ? 0 : r
            )
            .fill(.primary.opacity(0.1))
            .overlay(alignment: .leading) {
              if before {
                Rectangle().fill(.primary.opacity(0.25)).frame(width: 1, height: 14)
              }
            }
            .overlay(alignment: .bottomLeading) {
              if stack.active == window.id {
                Capsule().fill(window.active ? colors.ink : .primary).frame(width: 12, height: 3)
                  .padding(.leading, 10)
                  .padding(.bottom, 1)
              }
            }
          }
        }
        .background {
          let shape = RoundedRectangle(cornerRadius: 11)
          shape.fill(colors.fill.opacity(window.active ? 1 : 0))
            .strokeBorder(colors.border.opacity(window.active ? 1 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: window.active)
        }
        .overlay { groupPreview(window.id, ink: window.active ? colors.ink : .primary) }
        .contextMenu {
          Menu("Place in Space") { placement(window) }
          Menu("Anchor") { AnchorCommands(window: window, perform: perform) }
          WindowNameCommands(window: window, rename: rename, clear: clear)
          StackCommands(window: window, state: state, perform: perform)
        }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(window.active ? .isSelected : [])
        .accessibilityAction(named: "Rename Window…") { rename(window) }
        .accessibilityAction(named: "Move Earlier") {
          perform(.reorder(window.id, to: i - 1))
        }
        .accessibilityAction(named: "Move Later") {
          perform(.reorder(window.id, to: i + 1))
        }
        .offset(
          x: drag?.id == window.id && presentation.drag?.cancelled != true
            && presentation.drag?.grouping != true ? drag?.offset ?? 0 : 0
        )
        .opacity(
          drag?.id == window.id
            && (presentation.drag?.destination != nil || presentation.drag?.groupTarget != nil)
            ? 0.35 : 1
        )
        .zIndex(drag?.id == window.id ? 1 : 0)
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .global)
        } action: {
          frames[window.id] = $0
        }
        .highPriorityGesture(
          DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($drag) { value, state, _ in
              state = (window.id, value.translation.width)
            }
            .onChanged { value in
              if presentation.drag == nil, let panel = presentation.panel,
                let display = panel.screen
              {
                presentation.drag = BarDrag(
                  window: window, state: state, buttons: buttons(),
                  bar: panel.frame, visible: display.visibleFrame,
                  scale: display.backingScaleFactor,
                  grouping: NSEvent.modifierFlags.contains(.option),
                  icons: frames,
                  load: miniature)
              }
              presentation.drag?.move(to: value.location)
            }
            .onEnded { value in
              let action = presentation.drag?.release(
                at: value.location,
                center: frames[window.id].map { $0.midX + value.translation.width },
                centers: windows.map { frames[$0.id]?.midX ?? 0 })
              presentation.endDrag()
              if let action { perform(action) }
            }
        )
        .padding(.trailing, after ? 0 : 2)
      }
    }
    .fixedSize()
  }

  /// The eligible icons outlined while Option is held; the one under the pointer is framed
  /// and filled, so the target is clear before release without relying on colour.
  @ViewBuilder private func groupPreview(_ id: WindowID, ink: Color) -> some View {
    if let drag = presentation.drag, !drag.cancelled, drag.eligible.contains(id) {
      let target = drag.groupTarget == id
      RoundedRectangle(cornerRadius: 11)
        .strokeBorder(
          ink, style: StrokeStyle(lineWidth: target ? 2.5 : 1, dash: target ? [] : [3, 2])
        )
        .background(.primary.opacity(target ? 0.15 : 0), in: .rect(cornerRadius: 11))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}

private struct AnchorMark: View {
  let warning: Bool

  var body: some View {
    HStack(spacing: 0) {
      Path { path in
        path.addEllipse(in: CGRect(x: 3.5, y: 0.5, width: 3, height: 3))
        path.move(to: CGPoint(x: 5, y: 3.5))
        path.addLine(to: CGPoint(x: 5, y: 10))
        path.move(to: CGPoint(x: 2, y: 5))
        path.addLine(to: CGPoint(x: 8, y: 5))
        path.move(to: CGPoint(x: 0.5, y: 7))
        path.addQuadCurve(to: CGPoint(x: 5, y: 10), control: CGPoint(x: 1.5, y: 10))
        path.addQuadCurve(to: CGPoint(x: 9.5, y: 7), control: CGPoint(x: 8.5, y: 10))
      }
      .stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
      .frame(width: 10, height: 11)
      if warning { Text("!").font(.system(size: 10, weight: .heavy)) }
    }
    .padding(1.5)
    .foregroundStyle(Color(nsColor: .labelColor))
    .background(Color(nsColor: .windowBackgroundColor), in: .capsule)
  }
}

private struct AppIcon: View {
  let window: WindowID

  var body: some View {
    let pid = window.pid
    let icon =
      NSRunningApplication(processIdentifier: pid)?.icon
      ?? NSWorkspace.shared.runningApplications.first { $0.processIdentifier == pid }?.icon
    let image = icon.map(Image.init(nsImage:)) ?? Image(systemName: "macwindow")
    image.resizable()
      .scaledToFit()
      .frame(width: 18, height: 18)
  }
}
