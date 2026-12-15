import AppKit
import BallastCore
import SwiftUI

@MainActor
final class OverviewHost {
  struct Application {
    let pid: pid_t
    let restore: () -> Void
  }

  private(set) var panel: OverviewPanel?
  private let frontmost: () -> Application?
  private let present: (OverviewPanel) -> Void

  init(
    frontmost: @escaping () -> Application? = {
      guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
      return Application(pid: app.processIdentifier) {
        if !app.isTerminated { app.activate() }
      }
    },
    present: @escaping (OverviewPanel) -> Void = { $0.makeKeyAndOrderFront(nil) }
  ) {
    self.frontmost = frontmost
    self.present = present
  }

  func toggle(
    state: ObserverState, screens: [ScreenArea], previews: WindowPreviews,
    focusedWindow: WindowID? = nil, maxWidth: CGFloat = 640, excluding: WindowID? = nil,
    choose: @escaping (OverviewSelection) -> Void
  ) {
    if let panel { return panel.dismiss() }
    guard let primary = screens.first else { return }
    let app = frontmost()
    let previousName = focusedWindow.flatMap { id in state.windows.first { $0.id == id }?.name }
    let space = state.spaces.first(where: \.focused)
    let screen = screens.first(where: { $0.id == space?.screen }) ?? primary
    let visible = ScreenArea.flip(screen.visible, primary.frame.height)
    let width = min(maxWidth, visible.width * 0.92)
    let height = min(620, visible.height * 0.85)
    let frame = CGRect(
      x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
    let panel = OverviewPanel(
      frame: frame, picker: OverviewPicker(state: state, excluding: excluding), previews: previews
    ) { [weak self] window, restore in
      guard let self else { return }
      self.panel = nil
      if let window {
        choose(
          OverviewSelection(
            window: window, previous: focusedWindow, previousName: previousName, app: app?.pid))
      } else if restore, let app, app.pid != NSRunningApplication.current.processIdentifier {
        // A nonactivating panel normally leaves the original application in front.
        let current = self.frontmost()?.pid
        if current == nil || current == NSRunningApplication.current.processIdentifier {
          app.restore()
        }
      }
    }
    self.panel = panel
    present(panel)
  }
}

/// Takes typing focus without activating Ballast or changing the frontmost application.
final class OverviewPanel: NSPanel {
  let picker: OverviewPicker
  private let previews: WindowPreviews
  private let hadPreviews: Bool
  private enum Mode {
    case standalone((WindowSummary?, Bool) -> Void)
    /// The caller owns the lifetime; nil means cancel. Only an explicit dismiss closes it.
    case compare((WindowSummary?) -> Void)
  }
  private var mode: Mode?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  convenience init(
    frame: CGRect, picker: OverviewPicker, previews: WindowPreviews,
    finish: @escaping (WindowSummary?, Bool) -> Void
  ) {
    self.init(frame: frame, picker: picker, previews: previews, mode: .standalone(finish))
  }

  /// Choosing a partner leaves the panel up; the caller dismisses it when Compare changes state.
  convenience init(
    frame: CGRect, picker: OverviewPicker, previews: WindowPreviews,
    compare: @escaping (WindowSummary?) -> Void
  ) {
    self.init(frame: frame, picker: picker, previews: previews, mode: .compare(compare))
  }

  private init(frame: CGRect, picker: OverviewPicker, previews: WindowPreviews, mode: Mode) {
    self.picker = picker
    self.previews = previews
    hadPreviews = previews.allowed()
    self.mode = mode
    super.init(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    title = picker.comparing ? "Compare Windows" : "Overview"
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    hidesOnDeactivate = false
    isMovable = false
    isReleasedWhenClosed = false
    animationBehavior = .none
    isOpaque = false
    backgroundColor = .clear
    let host = FirstClickHostingView(
      rootView: OverviewView(
        picker: picker, previews: previews, choose: { [weak self] in self?.accept($0) },
        cancel: { [weak self] in self?.cancel() }))
    host.sizingOptions = []
    contentView = host
    NotificationCenter.default.addObserver(
      self, selector: #selector(displaysChanged(_:)),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  @objc private func displaysChanged(_ notification: Notification) { dismiss(restore: false) }

  func refreshPermissions(trusted: Bool) {
    if !trusted || hadPreviews != previews.allowed() {
      dismiss(restore: false)
    }
  }

  override func resignKey() {
    super.resignKey()
    // Menus and the paired window take focus during Compare; that must not end it.
    if case .standalone = mode { dismiss(restore: false) }
  }

  override func sendEvent(_ event: NSEvent) {
    // Let the input method handle candidate selection and composition first.
    if event.type == .keyDown,
      event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
      (firstResponder as? NSTextInputClient)?.hasMarkedText() != true
    {
      switch event.keyCode {
      case 125: picker.move(by: 1)
      case 126: picker.move(by: -1)
      case 36, 76: if let row = picker.selection { accept(row) }
      case 53: cancel()
      default: return super.sendEvent(event)
      }
      return
    }
    super.sendEvent(event)
  }

  private func cancel() {
    switch mode {
    case .compare(let compare): compare(nil)
    case .standalone: dismiss()
    case nil: break
    }
  }

  func accept(_ row: OverviewPicker.Row) {
    guard let current = picker.choosable(row) else { return }
    switch mode {
    case .compare(let compare): compare(current.item.window)
    case .standalone: dismiss(choosing: current.item.window)
    case nil: break
    }
  }

  /// A Compare panel never reports a cancel when the caller or a display change closes it.
  func dismiss(choosing window: WindowSummary? = nil, restore: Bool = true) {
    guard let mode else { return }
    self.mode = nil
    NotificationCenter.default.removeObserver(
      self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
    orderOut(nil)
    contentView = nil
    previews.dismiss()
    if case .standalone(let finish) = mode { finish(window, restore) }
  }
}
