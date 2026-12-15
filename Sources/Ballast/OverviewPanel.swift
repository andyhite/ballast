import AppKit
import BallastCore
import SwiftUI

@MainActor
final class OverviewHost {
  private(set) var panel: OverviewPanel?
  private let present: (OverviewPanel) -> Void

  init(present: @escaping (OverviewPanel) -> Void = { $0.makeKeyAndOrderFront(nil) }) {
    self.present = present
  }

  func toggle(
    state: ObserverState, screens: [ScreenArea], previews: WindowPreviews,
    maxWidth: CGFloat = 640, excluding: WindowID? = nil, choose: @escaping (WindowID) -> Void
  ) {
    if let panel { return panel.dismiss() }
    guard let primary = screens.first else { return }
    let focused = state.spaces.first(where: \.focused)?.screen
    let screen = screens.first(where: { $0.id == focused }) ?? primary
    let visible = ScreenArea.flip(screen.visible, primary.frame.height)
    let width = min(maxWidth, visible.width * 0.92)
    let height = min(620, visible.height * 0.85)
    let frame = CGRect(
      x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
    let panel = OverviewPanel(
      frame: frame, picker: OverviewPicker(state: state, excluding: excluding), previews: previews
    ) { [weak self] id in
      self?.panel = nil
      if let id { choose(id) }
    }
    self.panel = panel
    present(panel)
  }
}

/// Takes typing focus without activating Ballast or changing the frontmost application.
final class OverviewPanel: NSPanel {
  let picker: OverviewPicker
  private let previews: WindowPreviews
  private var finish: ((WindowID?) -> Void)?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  init(
    frame: CGRect, picker: OverviewPicker, previews: WindowPreviews,
    finish: @escaping (WindowID?) -> Void
  ) {
    self.picker = picker
    self.previews = previews
    self.finish = finish
    super.init(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    title = "Overview"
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
        cancel: { [weak self] in self?.dismiss() }))
    host.sizingOptions = []
    contentView = host
  }

  override func resignKey() {
    super.resignKey()
    dismiss()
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
      case 53: dismiss()
      default: return super.sendEvent(event)
      }
      return
    }
    super.sendEvent(event)
  }

  func accept(_ row: OverviewPicker.Row) {
    guard picker.contains(row) else { return }
    dismiss(choosing: row.id)
  }

  func dismiss(choosing id: WindowID? = nil) {
    guard let finish else { return }
    self.finish = nil
    orderOut(nil)
    contentView = nil
    previews.dismiss()
    finish(id)
  }
}
