import AppKit
import BallastCore
import SwiftUI
import Testing

@testable import Ballast

@Suite @MainActor struct OverviewPickerTests {
  private let spaces = SpaceModel(names: ["Work", "Notes"]).spaceOrder
  private let first = WindowID(pid: 987_654, number: 1)
  private let second = WindowID(pid: 987_654, number: 2)
  private let hidden = WindowID(pid: 987_655, number: 1)

  private var state: ObserverState {
    ObserverState(
      windows: [
        WindowSummary(id: first, app: "Editor", title: "Draft", space: spaces[0], active: true),
        WindowSummary(id: second, app: "Editor", title: "Draft", space: spaces[0]),
        WindowSummary(
          id: hidden, app: "Editor", title: "Draft", space: spaces[1], concealed: true,
          overflowed: true),
      ],
      spaces: [
        SpaceSummary(
          id: spaces[0], name: "Work", screen: 2, shown: true, focused: true, layout: .stack),
        SpaceSummary(
          id: spaces[1], name: "Notes", screen: 1, shown: false, focused: false, layout: .grid),
      ])
  }

  private var screens: [ScreenArea] {
    let primary = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let left = CGRect(x: -480, y: 100, width: 480, height: 400)
    return [
      ScreenArea(id: 1, frame: primary, visible: primary, primaryHeight: primary.height),
      ScreenArea(id: 2, frame: left, visible: left, primaryHeight: primary.height),
    ]
  }

  private func key(_ code: UInt16, characters: String = "", in panel: OverviewPanel) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    panel.sendEvent(event)
  }

  private func offscreen() -> OverviewHost {
    _ = NSApplication.shared
    return OverviewHost(
      frontmost: { nil },
      present: { panel in
        #expect(!panel.isVisible)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.animationBehavior == .none)
        panel.contentView?.layoutSubtreeIfNeeded()
      })
  }

  @Test func stackMembersAreSeparateRowsDescribedByGroupPosition() throws {
    var model = SpaceModel(names: ["Work"])
    let space = model.spaceOrder[0]
    for window in [first, second] { model.adopt(window, into: space) }
    model.group(second, with: first)
    let group = try #require(model.space(space)?.stackGroup(containing: first))
    let windows = [first, second].map {
      WindowSummary(id: $0, app: "Notes", title: "Doc \($0.number)", space: space, stack: group)
    }
    let summary = SpaceSummary(
      id: space, name: "Work", screen: 1, shown: false, focused: false, layout: .stack)
    let picker = OverviewPicker(state: ObserverState(windows: windows, spaces: [summary]))
    #expect(picker.rows.map(\.id) == [first, second])
    #expect(picker.rows.first?.label.contains("Stack Group, 1 of 2") == true)
    #expect(picker.rows.last?.label.contains("Stack Group, 2 of 2, selected") == true)
  }

  private var previews: WindowPreviews {
    WindowPreviews(enabled: { false }, currentName: { _ in nil })
  }

  @Test func keysFilterAndCommitOnlyTheSelectedIdentity() throws {
    let host = offscreen()
    var choices: [WindowID] = []
    host.toggle(state: state, screens: screens, previews: previews) { choices.append($0.id) }
    let panel = try #require(host.panel)
    let picker = panel.picker
    #expect(panel.frame.midX == -240 && panel.frame.midY == 300)
    #expect(picker.rows.map(\.id) == [first, second, hidden])
    #expect(picker.selection?.id == first)
    try key(126, in: panel)
    #expect(picker.selection?.id == first)
    try key(125, in: panel)
    #expect(picker.selection?.id == second)
    picker.query = "DRAFT"
    #expect(picker.selection?.id == second)
    picker.query = "Notes"
    #expect(picker.selection?.id == hidden)
    picker.query = ""
    try key(125, in: panel)
    #expect(picker.selection?.id == hidden)
    try key(126, in: panel)
    #expect(picker.selection?.id == second)
    var refreshed = state
    refreshed.windows.swapAt(0, 1)
    picker.update(refreshed)
    #expect(picker.selection?.id == second)
    #expect(choices.isEmpty)
    try key(36, in: panel)
    #expect(choices == [second])
    #expect(host.panel == nil)
  }

  @Test func escapeAndRepeatDiscardSearchWithoutChoosing() throws {
    let host = offscreen()
    var choices: [WindowID] = []
    func toggle() {
      host.toggle(state: state, screens: screens, previews: previews) { choices.append($0.id) }
    }
    toggle()
    let panel = try #require(host.panel)
    panel.picker.query = "Notes"
    try key(53, in: panel)
    #expect(host.panel == nil)
    toggle()
    #expect(host.panel?.picker.selection?.id == first)
    toggle()
    #expect(host.panel == nil && choices.isEmpty)
  }

  @Test func escapeAndRepeatRestoreOnlyDisplacedAppFocus() throws {
    _ = NSApplication.shared
    var front: pid_t? = first.pid
    var restored: [pid_t] = []
    let host = OverviewHost(
      frontmost: {
        front.map { pid in .init(pid: pid) { restored.append(pid) } }
      }, present: { $0.contentView?.layoutSubtreeIfNeeded() })
    func toggle() {
      host.toggle(state: state, screens: screens, previews: previews) { _ in
        Issue.record("Cancellation committed a window")
      }
    }
    toggle()
    front = NSRunningApplication.current.processIdentifier
    try key(53, in: #require(host.panel))
    #expect(restored == [first.pid])
    front = first.pid
    toggle()
    front = nil
    toggle()
    #expect(restored == [first.pid, first.pid])
    front = first.pid
    toggle()
    front = hidden.pid
    try key(53, in: #require(host.panel))
    #expect(restored == [first.pid, first.pid])
    toggle()
    front = NSRunningApplication.current.processIdentifier
    host.panel?.resignKey()
    #expect(host.panel == nil && restored == [first.pid, first.pid])
  }

  @Test func changedDisplaysAndPermissionsInvalidatePendingInput() throws {
    let host = offscreen()
    var access = false
    let source = WindowPreviews(
      enabled: { true }, currentName: { _ in nil }, preflight: { access }, capture: { _ in nil })
    for change in ["display", "accessibility", "screen recording"] {
      host.toggle(state: state, screens: screens, previews: source) { _ in
        Issue.record("Stale panel committed a window")
      }
      let panel = try #require(host.panel)
      let row = try #require(panel.picker.selection)
      panel.refreshPermissions(trusted: true)
      #expect(host.panel === panel)
      if change == "display" {
        NotificationCenter.default.post(
          name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
      } else {
        access = change == "screen recording"
        panel.refreshPermissions(trusted: change != "accessibility")
      }
      #expect(host.panel == nil)
      panel.accept(row)
      try key(36, in: panel)
      #expect(host.panel == nil)
    }
  }

  @Test func rowActionRejectsClosedAndExcludedRowsAndChoosesByID() throws {
    let host = offscreen()
    var choices: [WindowID] = []
    host.toggle(state: state, screens: screens, previews: previews, excluding: first) {
      choices.append($0.id)
    }
    let panel = try #require(host.panel)
    let picker = panel.picker
    let view = try #require(panel.contentView as? NSHostingView<OverviewView>)
    #expect(picker.rows.map(\.id) == [second, hidden])
    let closed = try #require(picker.selection)
    var refreshed = state
    refreshed.windows.removeAll { $0.id == second }
    picker.update(refreshed)
    view.rootView.choose(closed)
    #expect(choices.isEmpty && host.panel === panel)
    picker.update(state)
    try snapshot(panel, named: "choice")
    #expect(picker.selection?.id == hidden)
    view.rootView.choose(try #require(picker.rows.first))
    #expect(choices == [second])
    #expect(host.panel == nil)
  }

  @Test func visibleRowsRequestPreviewsAndEscapeCancelsPendingWork() throws {
    let host = offscreen()
    var tracker = WindowTracker()
    tracker.reconcile(pid: first.pid, listed: [first], alive: nil)
    var tracked = state
    let window = WindowSummary(
      id: first, app: "Editor", title: "Draft", name: tracker.name(of: first), space: spaces[0])
    tracked.windows = [window]
    var checks = 0
    let source = WindowPreviews(
      enabled: { true }, currentName: { tracker.name(of: $0) },
      preflight: {
        checks += 1
        return true
      }, capture: { _ in nil })
    host.toggle(state: tracked, screens: screens, previews: source) { _ in
      Issue.record("Escape must not choose a window")
    }
    let panel = try #require(host.panel)
    #expect(checks > 0)
    let task = try #require(source.preview(for: window).task)
    try key(53, in: panel)
    #expect(task.isCancelled)
  }

  @Test func emptyAndNoMatchesIgnoreReturnAndRecover() throws {
    let host = offscreen()
    var choices: [WindowID] = []
    host.toggle(state: state, screens: [], previews: previews) { choices.append($0.id) }
    #expect(host.panel == nil)
    host.toggle(state: ObserverState(), screens: screens, previews: previews) {
      choices.append($0.id)
    }
    let panel = try #require(host.panel)
    try snapshot(panel, named: "empty")
    try key(125, in: panel)
    try key(36, in: panel)
    panel.picker.update(state)
    panel.picker.query = "missing"
    #expect(panel.picker.selection == nil)
    try key(36, in: panel)
    #expect(choices.isEmpty && host.panel === panel)
    panel.picker.query = "editor"
    #expect(panel.picker.selection?.id == first)
    panel.dismiss()
  }

  private func descendant<T: NSView>(in view: NSView, matching matches: (T) -> Bool) -> T? {
    if let match = view as? T, matches(match) { return match }
    for child in view.subviews {
      if let match = descendant(in: child, matching: matches) { return match }
    }
    return nil
  }

  @Test func refiningScrolledResultsRevealsTheWindowReturnWillChoose() throws {
    let host = offscreen()
    var drafts = state
    drafts.windows = (1...301).map { number in
      WindowSummary(
        id: WindowID(pid: first.pid, number: number), app: "Editor", title: "Draft \(number)",
        space: spaces[0], active: number == 301)
    }
    var choices: [WindowID] = []
    host.toggle(state: drafts, screens: screens, previews: previews) { choices.append($0.id) }
    let panel = try #require(host.panel)
    let view = try #require(panel.contentView)
    let field = try #require(descendant(in: view) { (field: NSTextField) in field.isEditable })
    try #require(panel.makeFirstResponder(field))
    try key(19, characters: "2", in: panel)
    view.layoutSubtreeIfNeeded()
    try #require(panel.picker.selection?.id == second)

    let scroll = try #require(
      descendant(in: view) { (scroll: NSScrollView) in
        scroll.contentView.documentRect.height > scroll.contentSize.height
      })
    scroll.contentView.scroll(to: CGPoint(x: 0, y: 1600))
    scroll.reflectScrolledClipView(scroll.contentView)
    view.layoutSubtreeIfNeeded()
    try #require(scroll.documentVisibleRect.minY >= 1600)

    try key(18, characters: "1", in: panel)
    try snapshot(panel, named: "refined")
    let expected = WindowID(pid: first.pid, number: 21)
    #expect(panel.picker.query == "21")
    #expect(panel.picker.rows.first?.id == expected)
    #expect(panel.picker.selection?.id == expected)
    #expect(scroll.documentVisibleRect.minY == 0)
    try key(36, in: panel)
    #expect(choices == [expected])
  }

  @Test func narrowCrowdedPickerKeepsDuplicateLabelsAndReachesLastRow() throws {
    let host = offscreen()
    var crowded = state
    for number in 3...300 {
      crowded.windows.append(
        WindowSummary(
          id: WindowID(pid: first.pid, number: number), app: "Editor",
          title: "A very long title for a document in a narrow window — \(number)",
          space: spaces[0]))
    }
    var choices: [WindowID] = []
    host.toggle(state: crowded, screens: screens, previews: previews, maxWidth: 280) {
      choices.append($0.id)
    }
    let panel = try #require(host.panel)
    #expect(panel.frame.width == 280 && panel.frame.height < 400)
    let picker = panel.picker
    #expect(picker.rows[0].label == "Editor — Draft (1), Display 2 · Work")
    #expect(picker.rows[1].label == "Editor — Draft (2), Display 2 · Work")
    try snapshot(panel, named: "narrow")
    for _ in 1..<picker.rows.count {
      try key(125, in: panel)
      panel.contentView?.layoutSubtreeIfNeeded()
    }
    #expect(picker.selection?.id == hidden)
    try snapshot(panel, named: "crowded")
    try key(36, in: panel)
    #expect(choices == [hidden])
  }

  /// A real picking session, so the picker's mode comes from `ObserverState.comparison`.
  private func comparing(refusing: [WindowID: CompareRefusal] = [:]) throws -> ObserverState {
    var config = Configuration(spaces: [.init(id: 1, name: "Work")])
    let space = config.spaceOrder[0]
    config.setMapping(
      SetupMapping(assignments: [space: SpaceAssignment(role: .builtIn, layout: .stack)]),
      for: DisplaySetup(hasBuiltIn: true, externalCount: 0))
    var model = SpaceModel(configuration: config)
    for id in [first, second] { model.adopt(id, into: space) }
    model.focus(first)
    var session = SpaceSession(model: model)
    let display = DisplayDescriptor(
      id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800))
    session.setup.displaysChanged([display], model: model, saved: config.mappings)
    let input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), windows: [first, second],
      frames: [
        first: CGRect(x: 0, y: 0, width: 500, height: 800),
        second: CGRect(x: 500, y: 0, width: 500, height: 800),
      ])
    var compare = CompareSession()
    try compare.start(focused: first, in: session, input: input)
    var result = state
    result.comparison = compare
    result.comparisonRefusals = refusing
    return result
  }

  private func comparePanel(
    _ state: ObserverState, previews: WindowPreviews? = nil,
    chosen: @escaping (WindowSummary?) -> Void
  ) -> OverviewPanel {
    _ = NSApplication.shared
    return OverviewPanel(
      frame: CGRect(x: 0, y: 0, width: 280, height: 400),
      picker: OverviewPicker(state: state, excluding: first), previews: previews ?? self.previews,
      compare: chosen)
  }

  @Test func compareDistinguishesOffDesktopWindowsFromClosedOnes() throws {
    let panel = comparePanel(
      try comparing(refusing: [second: .notOnDesktop(second), hidden: .unavailable(hidden)])
    ) { _ in Issue.record("A disabled row was accepted") }
    let rows = panel.picker.rows
    #expect(rows[0].reason == "Window is minimized, hidden or in full screen")
    #expect(rows[0].label.hasSuffix("Window is minimized, hidden or in full screen"))
    #expect(rows[1].reason == "Window is no longer available")
    try snapshot(panel, named: "compare-off-desktop")
    panel.dismiss(restore: false)
  }

  @Test func compareDimsInfeasibleRowsAndGuardsReturnAndPointer() throws {
    var chosen: [WindowSummary?] = []
    let panel = comparePanel(try comparing(refusing: [second: .tooNarrow])) { chosen.append($0) }
    let picker = panel.picker
    let plain = OverviewPicker(state: state, excluding: first)
    #expect(picker.comparing && !plain.comparing)
    #expect(picker.rows.map(\.id) == [second, hidden])
    // Duplicate titles stay distinguishable and the reason is spoken with the label.
    #expect(
      picker.rows[0].label
        == "\(plain.rows[0].label), unavailable: \(CompareRefusal.tooNarrow.explanation)")
    #expect(picker.rows[1].label == plain.rows[1].label)
    let view = try #require(panel.contentView as? NSHostingView<OverviewView>)
    try snapshot(panel, named: "compare-refused")
    #expect(picker.selection?.id == second)
    try key(36, in: panel)
    view.rootView.choose(picker.rows[0])
    #expect(chosen.isEmpty)
    try key(125, in: panel)
    try key(36, in: panel)
    #expect(chosen.map { $0?.id } == [hidden])
    // The panel stays up for the caller to dismiss and keeps accepting input.
    #expect(panel.contentView != nil)
    try key(126, in: panel)
    #expect(picker.selection?.id == second)
    panel.dismiss(restore: false)
    #expect(chosen.count == 1)
  }

  @Test func compareRowsFollowStateUpdatesAndRejectStaleActivation() throws {
    var chosen: [WindowSummary?] = []
    let free = try comparing()
    let panel = comparePanel(free) { chosen.append($0) }
    let picker = panel.picker
    let view = try #require(panel.contentView as? NSHostingView<OverviewView>)
    let stale = picker.rows[0]
    #expect(stale.refusal == nil)
    picker.update(try comparing(refusing: [second: .tooShort]))
    #expect(picker.rows[0].refusal == .tooShort)
    view.rootView.choose(stale)
    try key(36, in: panel)
    #expect(chosen.isEmpty)
    picker.update(free)
    try key(36, in: panel)
    #expect(chosen.map { $0?.id } == [second])
    panel.dismiss(restore: false)
  }

  @Test func compareCancelsOnlyOnUserActionAndNeverOnProgrammaticClose() throws {
    var events: [WindowID?] = []
    let panel = comparePanel(try comparing()) { events.append($0?.id) }
    panel.resignKey()
    #expect(events.isEmpty && panel.contentView != nil)
    try key(53, in: panel)
    #expect(events.count == 1 && events[0] == nil && panel.contentView != nil)

    // Even with nothing to choose, Escape cancels and Return does nothing.
    var empty = try comparing()
    empty.windows = []
    let bare = comparePanel(empty) { events.append($0?.id) }
    #expect(bare.picker.rows.isEmpty)
    try key(36, in: bare)
    #expect(events.count == 1)
    try key(53, in: bare)
    #expect(events.count == 2)
    bare.dismiss(restore: false)
    NotificationCenter.default.post(
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    #expect(panel.contentView == nil)
    #expect(events.count == 2)
  }

  @Test func compareSearchTakesKeyboardInputWithSnapshotsDenied() throws {
    let source = WindowPreviews(
      enabled: { true }, currentName: { _ in nil }, preflight: { false },
      capture: { _ in
        Issue.record("Unexpected capture")
        return nil
      })
    var events: [WindowID?] = []
    let panel = comparePanel(try comparing(), previews: source) { events.append($0?.id) }
    let view = try #require(panel.contentView)
    view.layoutSubtreeIfNeeded()
    let field = try #require(descendant(in: view) { (field: NSTextField) in field.isEditable })
    try #require(panel.makeFirstResponder(field))
    try key(45, characters: "n", in: panel)
    #expect(panel.picker.query == "n" && panel.picker.selection?.id == hidden)
    try key(36, in: panel)
    #expect(events == [hidden])
    panel.dismiss(restore: false)
  }

  private func snapshot(_ panel: OverviewPanel, named name: String) throws {
    let view = try #require(panel.contentView)
    view.layoutSubtreeIfNeeded()
    #expect(view.bounds.size == panel.frame.size)
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let image = try #require(bitmap.cgImage)
    #if compiler(>=6.4)
      Attachment.record(image, named: name, as: .png)
    #endif
  }
}
