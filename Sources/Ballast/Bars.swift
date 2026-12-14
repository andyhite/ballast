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
    let material = NSVisualEffectView()
    material.material = .titlebar
    material.blendingMode = .behindWindow
    material.state = .active
    let host = FirstClickHostingView(rootView: content)
    // The panel's frame comes only from its screen's strip, never from the content.
    host.sizingOptions = []
    host.frame = material.bounds
    host.autoresizingMask = [.width, .height]
    material.addSubview(host)
    contentView = material
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// Bar controls act on the first click, without activating Ballast.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Both bars of one screen: Space Bar leading, App Bar trailing, sharing the strip.
struct BarView: View {
  let controller: Controller
  let screen: UInt32

  var body: some View {
    let spaces = controller.state.spaces.filter { $0.screen == screen }
    let shown = spaces.first(where: \.shown)?.id
    HStack(spacing: 8) {
      SpaceBar(spaces: spaces) { controller.perform(.showSpace($0)) }
        .frame(maxWidth: .infinity, alignment: .leading)
      AppBar(windows: controller.state.windows.filter { $0.space == shown })
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .padding(.horizontal, 8)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .controlSize(.small)
    .buttonStyle(.accessoryBar)
    .menuStyle(.button)
  }
}

/// The screen's Spaces in global order; a menu when they do not fit.
private struct SpaceBar: View {
  let spaces: [SpaceSummary]
  let show: (SpaceID) -> Void

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 2) {
        ForEach(spaces) { space in
          Button {
            show(space.id)
          } label: {
            Text(space.name).fontWeight(space.shown ? .semibold : .regular)
          }
          .accessibilityAddTraits(space.shown ? .isSelected : [])
        }
      }
      .fixedSize()
      Menu(spaces.first(where: \.shown)?.name ?? "Spaces") {
        ForEach(spaces) { space in
          Button("\(space.shown ? "✓ " : "")\(space.name)") { show(space.id) }
        }
      }
      .fixedSize()
      .accessibilityLabel("Spaces")
    }
  }
}

/// The shown Space's windows in Space order: icons with names, then icons alone, then a menu.
private struct AppBar: View {
  let windows: [WindowSummary]

  var body: some View {
    ViewThatFits(in: .horizontal) {
      items(named: true)
      items(named: false)
      Menu("\(windows.count) Windows") {
        ForEach(windows) { window in
          Label {
            Text(window.app)
          } icon: {
            icon(window)
          }
        }
      }
      .fixedSize()
    }
  }

  private func items(named: Bool) -> some View {
    HStack(spacing: 6) {
      ForEach(windows) { window in
        HStack(spacing: 4) {
          icon(window)
          if named { Text(window.app).lineLimit(1) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.app)
      }
    }
    .fixedSize()
  }

  private func icon(_ window: WindowSummary) -> some View {
    Image(nsImage: NSRunningApplication(processIdentifier: window.id.pid)?.icon ?? NSImage())
      .resizable()
      .frame(width: 16, height: 16)
  }
}
