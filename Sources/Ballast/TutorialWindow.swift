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
      let action = Tutorial.action(
        for: combo, in: controller.config, conflicts: controller.shortcutConflicts)
    else { return false }
    // A held key repeats; only the first press runs, so one lesson never spills into the next.
    if !event.isARepeat { session.tutorial.perform(action) }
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
      windowRow
      moveButtons
      Spacer(minLength: 0)
      footer
    }
    .padding(24)
    .frame(width: 488, height: 600)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Ballast Tutorial")
  }

  private func guide(_ lesson: Tutorial.Lesson) -> some View {
    let all = Tutorial.Lesson.allCases
    let shortcuts = controller.config.shortcuts
    let conflicts = controller.shortcutConflicts
    let name = tutorial.shortcutName(in: shortcuts, conflicts: conflicts)
    return VStack(alignment: .leading, spacing: 8) {
      Text("Step \(all.firstIndex(of: lesson)! + 1) of \(all.count)")
        .foregroundStyle(.secondary)
      Text(lesson.title)
        .font(.title2.bold())
        .accessibilityAddTraits(.isHeader)
      Text(lesson.instruction)
        .fixedSize(horizontal: false, vertical: true)
      Text(
        Tutorial.keyPrompt(
          for: name, title: name.map(controller.title(of:)) ?? "", in: shortcuts,
          conflicts: conflicts)
      )
      .font(.headline)
      .fixedSize(horizontal: false, vertical: true)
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

  /// Every window of the shown sample Space, including those the layout hides, so focusing
  /// another never depends on which tiles the preview shows.
  private var windowRow: some View {
    let focus = tutorial.model.focusTarget
    return HStack {
      ForEach(tutorial.windows, id: \.self) { window in
        let title = tutorial.title(of: window)
        Button(title) { perform(.focusWindow(window)) }
          .buttonStyle(.bordered)
          .tint(window == focus ? .accentColor : nil)
          .accessibilityLabel("Focus sample window \(title)")
          .accessibilityAddTraits(window == focus ? .isSelected : [])
      }
    }
  }

  private var moveButtons: some View {
    let earlier = tutorial.move(by: -1)
    let later = tutorial.move(by: 1)
    return HStack {
      Button("Move Earlier") { if let earlier { perform(earlier) } }
        .disabled(earlier == nil)
      Button("Move Later") { if let later { perform(later) } }
        .disabled(later == nil)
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
