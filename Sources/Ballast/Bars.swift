import AppKit
import BallastCore
import SwiftUI

/// One bar panel per screen that has a bar strip. A screen whose strip did not move keeps its
/// panel untouched; a screen that went away takes its panel with it.
@MainActor
final class BarHost {
  private var panels: [UInt32: BarPanel] = [:]

  func update<Content: View>(
    _ screens: [ScreenArea], primaryHeight: CGFloat, content: (UInt32) -> Content
  ) {
    var frames: [UInt32: CGRect] = [:]
    for screen in screens {
      if let bar = screen.bar { frames[screen.id] = ScreenArea.flip(bar, primaryHeight) }
    }
    for (id, panel) in panels where frames[id] == nil {
      panel.close()
      panels[id] = nil
    }
    for (id, frame) in frames {
      if let panel = panels[id] {
        if panel.frame != frame { panel.setFrame(frame, display: true) }
      } else {
        let panel = BarPanel(frame: frame, content: content(id))
        panels[id] = panel
        panel.orderFrontRegardless()
      }
    }
  }
}

/// A borderless panel that never becomes key or main, so clicking a bar leaves typing focus
/// where it was. It joins every macOS Space but not as a fullscreen auxiliary, so it stays
/// out of native fullscreen Spaces. Ballast never observes its own windows.
private final class BarPanel: NSPanel {
  init<Content: View>(frame: CGRect, content: Content) {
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
    // The panel's frame comes only from its screen's strip, never from the content.
    host.sizingOptions = []
    contentView = host
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// Bar controls act on the first click, without activating Ballast.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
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
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var opaque

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 14)
    let island = content.frame(height: 28).padding(3)
    if #available(macOS 26, *) {
      island.glassEffect(.regular, in: shape)
    } else {
      island
        .background {
          if opaque {
            shape.fill(Color(nsColor: .windowBackgroundColor))
          } else {
            IslandMaterial()
          }
        }
        .overlay {
          shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.14), lineWidth: 1)
            .allowsHitTesting(false)
        }
    }
  }
}

private struct BarButtonStyle: ButtonStyle {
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
  @GestureState private var target: SpaceID?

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
    return HStack(spacing: 12) {
      Color.clear.overlay(alignment: centered ? .trailing : .leading) {
        if !entries.isEmpty {
          SpaceBarRow(entries: entries, screen: screen, controller: controller, target: target)
            .modifier(Island())
        }
      }
      Color.clear.overlay(alignment: centered ? .leading : .trailing) {
        if !windows.isEmpty {
          AppBar(
            windows: windows, target: $target,
            destination: { controller.spaceBarTarget(on: screen, at: $0) },
            perform: controller.perform
          )
          .modifier(Island())
        }
      }
    }
    .padding(.horizontal, 8)
    .font(.system(size: 12, weight: .medium))
    .buttonStyle(BarButtonStyle())
    .menuStyle(.borderlessButton)
    .controlSize(.small)
  }
}

/// One drop target per Space, including empty Spaces. Window shortcuts live in its menu.
private struct SpaceBarRow: View {
  let entries: [SpaceBarEntry]
  let screen: UInt32
  let controller: Controller
  let target: SpaceID?
  @Namespace private var selection
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let destination = controller.slidingTo
    let selected =
      entries.first(where: { $0.id == destination })?.id ?? entries.first(where: \.space.shown)?.id
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 2) {
        ForEach(entries) { entry in
          let space = entry.space
          let focused = destination.map { $0 == space.id } ?? space.focused
          let tint = focused ? Color.accentColor : Color.primary
          Button {
            controller.perform(.showSpace(entry.id))
          } label: {
            HStack(spacing: 6) {
              Miniature(entry: entry, tint: tint)
              Text(space.name)
                .lineLimit(1)
                .frame(maxWidth: 120)
                .foregroundStyle(entry.apps.isEmpty && selected != space.id ? .secondary : .primary)
            }
            .padding(.horizontal, 9)
          }
          .background {
            if space.id == selected {
              RoundedRectangle(cornerRadius: 11)
                .fill(tint.opacity(focused ? 0.18 : 0.1))
                .strokeBorder(tint.opacity(contrast == .increased ? 0.8 : 0.28))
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
            controller.placeSpaceBarItem(entry.id, on: screen, at: $0)
          }
          .onDisappear { controller.placeSpaceBarItem(entry.id, on: screen, at: nil) }
        }
      }
      .fixedSize()
      .animation(reduceMotion ? nil : .easeOut(duration: SlideOverlay.duration), value: selected)
      Menu("Spaces") {
        ForEach(entries) { entry in
          SpaceMenu(entry: entry, controller: controller)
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
        let tileColor = tint.opacity(tile.window == active ? 0.94 : 0.42)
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
    if controller.unsavedLayout(of: space.id) != nil {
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
        Text("\(item.window.active ? "✓ " : "")\(item.label)")
      } icon: {
        AppIcon(pid: item.window.id.pid)
      }
    }
  }
}

/// Keep Space order, including floats and windows the layout hid. On crowded displays
/// discard the fixed title slot first, then fall back to a menu.
private struct AppBar: View {
  let windows: [WindowSummary]
  let target: GestureState<SpaceID?>
  let destination: (CGPoint) -> SpaceID?
  let perform: (WindowAction) -> Void
  @State private var centers: [WindowID: CGFloat] = [:]
  @GestureState private var drag: (id: WindowID, offset: CGFloat)?
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let labels = BallastCore.AppBar.labels(windows.map { ($0.app, $0.title) })
    ViewThatFits(in: .horizontal) {
      items(labels, named: true)
      items(labels, named: false)
      Menu("Windows") {
        ForEach(Array(windows.enumerated()), id: \.element.id) { i, window in
          Button {
            perform(.focusWindow(window.id))
          } label: {
            Label {
              Text("\(window.active ? "✓ " : "")\(labels[i])")
            } icon: {
              AppIcon(pid: window.id.pid)
            }
          }
        }
      }
      .fixedSize()
      .accessibilityLabel("Windows")
    }
  }

  private func items(_ labels: [String], named: Bool) -> some View {
    HStack(spacing: 2) {
      ForEach(Array(windows.enumerated()), id: \.element.id) { i, window in
        Button {
          perform(.focusWindow(window.id))
        } label: {
          HStack(spacing: 6) {
            AppIcon(pid: window.id.pid)
            if named && window.active {
              Text(labels[i])
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 112, alignment: .leading)
                .fontWeight(.semibold)
            }
          }
          .padding(.horizontal, 7)
        }
        .background {
          let shape = RoundedRectangle(cornerRadius: 11)
          shape.fill(.primary.opacity(window.active ? 0.12 : 0))
            .strokeBorder(
              .primary.opacity(window.active ? (contrast == .increased ? 0.8 : 0.2) : 0)
            )
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: window.active)
        }
        .help("\(window.app): \(labels[i])")
        .accessibilityLabel("\(window.app), \(labels[i])")
        .accessibilityAddTraits(window.active ? .isSelected : [])
        .accessibilityAction(named: "Move Earlier") { perform(.reorder(window.id, to: i - 1)) }
        .accessibilityAction(named: "Move Later") { perform(.reorder(window.id, to: i + 1)) }
        .offset(x: drag?.id == window.id ? drag?.offset ?? 0 : 0)
        .opacity(drag?.id == window.id && target.wrappedValue != nil ? 0.35 : 1)
        .zIndex(drag?.id == window.id ? 1 : 0)
        .onGeometryChange(for: CGFloat.self) {
          $0.frame(in: .global).midX
        } action: {
          centers[window.id] = $0
        }
        .highPriorityGesture(
          DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($drag) { value, state, _ in
              state = (window.id, value.translation.width)
            }
            .updating(target) { value, state, _ in
              state = destination(value.location)
            }
            .onEnded { value in
              if let space = destination(value.location) {
                perform(.sendWindow(window.id, to: space))
                return
              }
              guard let center = centers[window.id] else { return }
              let x = center + value.translation.width
              let position = BallastCore.AppBar.dropPosition(
                of: i, at: x, centers: windows.map { centers[$0.id] ?? 0 })
              perform(.reorder(window.id, to: position))
            })
      }
    }
    .fixedSize()
  }
}

private struct AppIcon: View {
  let pid: pid_t

  var body: some View {
    let icon =
      NSRunningApplication(processIdentifier: pid)?.icon
      ?? NSWorkspace.shared.runningApplications.first { $0.processIdentifier == pid }?.icon
    let image = icon.map(Image.init(nsImage:)) ?? Image(systemName: "macwindow")
    image.resizable()
      .scaledToFit()
      .frame(width: 18, height: 18)
  }
}
