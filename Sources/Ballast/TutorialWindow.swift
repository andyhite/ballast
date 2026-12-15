import AppKit
import BallastCore
import SwiftUI

/// The sample desktop the tutorial view shows and the key monitor drives.
@MainActor @Observable
private final class TutorialSession {
  var tutorial = Tutorial()
}

/// The interactive tutorial. Replayable from the menu at any time; nothing about it is saved.
/// While it is the key window, Ballast's global keys are off and the user's own key combos
/// drive only the sample, so practising never moves a real window.
@MainActor
final class TutorialWindow: NSObject, NSWindowDelegate {
  private unowned let controller: Controller
  private let session = TutorialSession()
  private var window: NSWindow?
  private var monitor: Any?

  init(controller: Controller) { self.controller = controller }

  /// Opens the tutorial from its first lesson, or brings the open one forward as it is.
  func show() {
    if window == nil {
      session.tutorial.replay()
      let hosting = NSHostingController(
        rootView: TutorialView(
          session: session, controller: controller, close: { [weak self] in self?.window?.close() }
        ))
      let window = NSWindow(contentViewController: hosting)
      window.title = "Ballast Tutorial"
      window.styleMask = [.titled, .closable]
      window.isReleasedWhenClosed = false
      window.delegate = self
      window.center()
      self.window = window
    }
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
  }

  func windowDidBecomeKey(_ notification: Notification) {
    controller.setTutorialKeys(true)
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let used = MainActor.assumeIsolated { self?.handle(event) ?? false }
      return used ? nil : event
    }
  }

  func windowDidResignKey(_ notification: Notification) { stopKeys() }

  func windowWillClose(_ notification: Notification) {
    stopKeys()
    window = nil
  }

  private func stopKeys() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    controller.setTutorialKeys(false)
  }

  /// Runs a key the user bound in Ballast on the sample; every other key reaches the window.
  private func handle(_ event: NSEvent) -> Bool {
    guard event.window === window, let combo = KeyCombo(event: event),
      let action = Tutorial.action(for: combo, in: controller.config)
    else { return false }
    session.tutorial.perform(action)
    return true
  }
}

private struct TutorialView: View {
  let session: TutorialSession
  let controller: Controller
  let close: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var tutorial: Tutorial { session.tutorial }

  private func perform(_ action: WindowAction) { session.tutorial.perform(action) }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let lesson = tutorial.lesson {
        guide(lesson)
      } else {
        finished
      }
      spaceBar
      preview
      moveButtons
      Spacer(minLength: 0)
      footer
    }
    .padding(24)
    .frame(width: 488, height: 560)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Ballast Tutorial")
  }

  private func guide(_ lesson: Tutorial.Lesson) -> some View {
    let all = Tutorial.Lesson.allCases
    let shortcut = Tutorial.shortcut(for: lesson, in: controller.config.shortcuts)
    let title = controller.title(of: lesson.shortcutName)
    return VStack(alignment: .leading, spacing: 8) {
      Text("Step \(all.firstIndex(of: lesson)! + 1) of \(all.count)")
        .foregroundStyle(.secondary)
      Text(lesson.title)
        .font(.title2.bold())
        .accessibilityAddTraits(.isHeader)
      Text(lesson.instruction)
        .fixedSize(horizontal: false, vertical: true)
      if let shortcut {
        Text("Press \(shortcut.symbols) (\(title)).")
          .font(.headline)
          .accessibilityLabel("Shortcut for \(title): \(shortcut.symbols)")
      } else {
        Text("\(title) has no shortcut. Set one in Settings, or use the way below.")
          .font(.headline)
      }
      Text(lesson.alternative)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var finished: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("You're ready")
        .font(.title2.bold())
        .accessibilityAddTraits(.isHeader)
      Text(
        tutorial.skipped.isEmpty
          ? "You switched Spaces, changed a layout, and focused and moved a window. The same "
            + "keys work on your real windows once this tutorial is closed."
          : "You skipped \(tutorial.skipped.count) of \(Tutorial.Lesson.allCases.count) steps. "
            + "Replay any time from Interactive Tutorial in the menu bar."
      )
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var spaceBar: some View {
    HStack {
      ForEach(tutorial.model.spaces) { space in
        let shown = space.id == tutorial.model.focusedSpace
        Button(space.name) {
          if let i = tutorial.model.spaceOrder.firstIndex(of: space.id) {
            perform(.showSpaceAt(i))
          }
        }
        .buttonStyle(.bordered)
        .tint(shown ? .accentColor : nil)
        .accessibilityLabel("Sample Space \(space.name)")
        .accessibilityAddTraits(shown ? .isSelected : [])
      }
      Spacer()
      Picker(
        "Layout",
        selection: Binding(get: { tutorial.layout }, set: { perform(.setFocusedLayout($0)) })
      ) {
        ForEach(LayoutName.all, id: \.self) { Text($0.title).tag($0) }
      }
      .fixedSize()
    }
  }

  private var preview: some View {
    let shown = tutorial.arrangement
    let focus = tutorial.model.focusTarget
    // Drawn back to front: the window a layout raises goes last.
    let all = shown.tiles + shown.floats
    let frames = all.filter { $0.window != shown.raised } + all.filter { $0.window == shown.raised }
    let screen = Tutorial.screen
    return ZStack(alignment: .topLeading) {
      RoundedRectangle(cornerRadius: 8)
        .fill(.quaternary)
        .accessibilityHidden(true)
      ForEach(frames, id: \.window) { tile in
        let focused = tile.window == focus
        Button {
          perform(.focusWindow(tile.window))
        } label: {
          RoundedRectangle(cornerRadius: 6)
            .fill(.background)
            .overlay {
              RoundedRectangle(cornerRadius: 6)
                .strokeBorder(focused ? Color.accentColor : .secondary, lineWidth: focused ? 3 : 1)
            }
            .overlay { Text(tutorial.title(of: tile.window)).font(.callout) }
        }
        .buttonStyle(.plain)
        .frame(width: tile.frame.width, height: tile.frame.height)
        .offset(x: tile.frame.minX, y: tile.frame.minY)
        .accessibilityLabel("Sample window \(tutorial.title(of: tile.window))")
        .accessibilityAddTraits(focused ? .isSelected : [])
      }
    }
    .frame(width: screen.width, height: screen.height)
    .clipped()
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: tutorial)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Preview of sample Space, \(tutorial.layout.title) layout")
  }

  private var moveButtons: some View {
    let windows = tutorial.model.space(tutorial.model.focusedSpace)?.windows ?? []
    let focus = tutorial.model.focusTarget
    let i = focus.flatMap { windows.firstIndex(of: $0) }
    return HStack {
      Button("Move Earlier") { if let focus, let i { perform(.reorder(focus, to: i - 1)) } }
        .disabled(i == nil || i == 0)
      Button("Move Later") { if let focus, let i { perform(.reorder(focus, to: i + 1)) } }
        .disabled(i == nil || i == windows.count - 1)
    }
  }

  private var footer: some View {
    HStack {
      Button("Start Over") { session.tutorial.replay() }
      Spacer()
      Button("Close", action: close)
        .keyboardShortcut(.cancelAction)
      if tutorial.isComplete {
        Button("Done", action: close)
          .keyboardShortcut(.defaultAction)
      } else {
        Button("Skip Step") { session.tutorial.skipLesson() }
          .keyboardShortcut(.defaultAction)
      }
    }
  }
}
