import AppKit
import BallastCore
import SwiftUI
import Testing

@testable import Ballast

private let local = WindowID(pid: 987_654, number: 1)
private let remote = WindowID(pid: local.pid, number: 2)
private let draft = WindowID(pid: local.pid, number: 5)
private let other = WindowID(pid: local.pid, number: 4)

/// The observer's per-app routes behind `WindowTracking`: the real path to names, rename and quit.
struct TrackedApps: WindowTracking {
  private var apps: [Int32: NativeTabRouting<String>] = [:]
  private(set) var windows: Set<WindowID> = []

  var listed: Set<WindowID> { apps.values.reduce(into: []) { $0.formUnion($1.listed) } }

  func name(of window: WindowID) -> WindowName? { apps[window.pid]?.name(of: window) }

  func isPresent(_ window: WindowID) -> Bool { apps[window.pid]?.listed.contains(window) ?? false }

  @discardableResult
  mutating func reconcile(
    pid: Int32, listed: [WindowID]?, alive: Set<WindowID>?, replaced: Set<WindowID> = []
  ) -> WindowDelta {
    let delta = apps[pid, default: NativeTabRouting(pid: pid)].reconcile(
      listed: listed, alive: alive, replaced: replaced
    ) { _ in nil }.delta
    windows.formUnion(delta.added)
    windows.subtract(delta.removed)
    return delta
  }

  @discardableResult
  mutating func rename(_ name: WindowName, to input: String?) -> Bool {
    apps[name.window.pid]?.rename(name, to: input) ?? false
  }

  @discardableResult
  mutating func terminate(_ pid: Int32) -> WindowDelta {
    let delta = apps[pid]?.terminate() ?? WindowDelta()
    windows.subtract(delta.removed)
    return delta
  }
}

/// The same app has windows on both displays and two in the inactive Space.
final class Desktop: CompareDesktop, ConcealClient {
  var screens = [0, 1000].enumerated().map { index, x in
    let frame = CGRect(x: x, y: 0, width: 1000, height: 800)
    return ScreenArea(id: UInt32(index + 1), frame: frame, visible: frame, primaryHeight: 800)
  }
  var displays: [DisplayDescriptor] {
    screens.map {
      DisplayDescriptor(
        id: $0.id, isBuiltIn: $0.id == 1,
        frame: DisplayFrame(x: $0.id == 1 ? 0 : 1000, y: 0, width: 1000, height: 800))
    }
  }
  var client: Desktop { self }
  var carried = Recovery()
  var frames: [WindowID: CGRect] = [:]
  var moves: [WindowID] = []
  var saved: RecoveryState?
  var savedKeys: [WindowID: WindowKey] = [:]
  var missingKeys: [WindowID] = []
  func missingRecoveryKey(_ window: WindowID) { missingKeys.append(window) }
  var activated: [WindowID] = []
  var tracker = TrackedApps()
  let gate = OwnerGate(clock: { 1 })
  var processStart: Double = 1
  var frontmost = local.pid
  var focused: WindowID? = local
  var refused: WindowID?
  var minimumWidths: [WindowID: CGFloat] = [:]
  var beforeActivation: (() -> Void)?
  var beforeEligibility: (() -> Void)?
  var onWrite: (() -> Void)?
  var onPersist: (() -> Void)?
  var unconcealable: Set<WindowID> = []
  var refusesFocus = false
  var selection: OverviewSelection?
  var current: Bool {
    guard let selection else { return true }
    let focus = gate.ask(frontmost) { .success(focused) }
    return selection.isCurrent(tracker: tracker, frontmost: frontmost, focused: focus)
  }

  var reserved: WindowFrame?
  func setReservedSource(_ source: WindowFrame?) { reserved = source }
  var comparisonFocus: WindowID? { focused }
  var applier = FrameApplier()
  func learnComparisonMinimum(_ window: WindowID, size: CGSize) {
    applier.raiseMinimum(for: window, to: size)
  }
  func isCurrent() -> Bool { current }
  func activate(_ window: WindowID, confirming current: @escaping () -> Bool) -> Bool {
    current() && activate(window)
  }
  func key(_ window: WindowID) -> WindowKey? {
    WindowKey(pid: window.pid, started: processStart, number: window.number)
  }
  var allowsPlacement: ((WindowID) -> Result<Bool, FrameError>)?
  func desktopPlacement(_ window: WindowID) -> Result<Bool, FrameError> {
    allowsPlacement?(window) ?? .success(tracker.listed.contains(window))
  }
  func canRecordHide(_ window: WindowID) -> Bool {
    beforeEligibility?()
    beforeEligibility = nil
    return !unconcealable.contains(window) && key(window) != nil
  }
  func isAppHidden(_ pid: Int32) -> Bool { false }
  func destination(of window: WindowID) -> CGRect? { nil }
  func persist(_ state: RecoveryState) -> Bool {
    onPersist?()
    saved = state
    return true
  }
  func willMove(
    hiding: [WindowID], showing: [WindowID], from: [WindowFrame], to: [WindowFrame]
  ) -> Bool { current }
  private(set) var failedMoves = 0
  func moveFailed() { failedMoves += 1 }
  func releaseFocus(from parked: [WindowID]) -> WindowID? {
    guard let focused, parked.contains(focused) else { return nil }
    if refusesFocus { return focused }
    self.focused = nil
    return nil
  }
  func activate(_ window: WindowID) -> Bool {
    beforeActivation?()
    guard current, !refusesFocus else { return false }
    activated.append(window)
    frontmost = window.pid
    focused = window
    return true
  }
  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    frames[window].map { .success($0) } ?? .failure(.rejected)
  }
  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    guard refused != window else { return .failure(.rejected) }
    frames[window] = target
    if let minimum = minimumWidths[window] {
      frames[window]?.size.width = max(target.width, minimum)
    }
    moves.append(window)
    onWrite?()
    return .success(())
  }
  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> { .success(false) }
}

@Suite @MainActor struct OverviewSelectionTests {
  private final class Scene {
    let desk = Desktop()
    var session: SpaceSession
    let spaces: [SpaceID]
    let layout: LayoutName

    init(overflow: Bool) throws {
      layout = overflow ? .monocle : .stack
      var config = Configuration(spaces: (1...3).map { .init(id: UInt64($0), name: "Space \($0)") })
      spaces = config.spaceOrder
      config.setMapping(
        SetupMapping(assignments: [
          spaces[0]: SpaceAssignment(role: .builtIn, layout: .stack),
          spaces[1]: SpaceAssignment(role: .external(1), layout: .stack),
          spaces[2]: SpaceAssignment(role: .external(1), layout: layout),
        ]), for: DisplaySetup(hasBuiltIn: true, externalCount: 1))
      var model = SpaceModel(configuration: config)
      for (id, index) in [(local, 0), (remote, 1), (other, 2), (draft, 2)] {
        model.adopt(id, into: spaces[index])
        desk.frames[id] = desk.screens[index == 0 ? 0 : 1].visible
      }
      desk.tracker.reconcile(pid: local.pid, listed: [local, remote, other, draft], alive: nil)
      for id in [draft, other, remote, local] { model.focus(id) }
      session = SpaceSession(model: model)
      session.setup.displaysChanged(desk.displays, model: model, saved: config.mappings)
      if overflow {
        session.setup.show(spaces[2])
        let pass = layoutPass(model.space(spaces[2])!, desk.screens[1])
        _ = try session.place(pass, desktop: desk) { _ in }.get()
        try #require(session.overflowed == [draft])
        session.setup.show(spaces[1])
      }
      _ = try session.showShown(desktop: desk).get()
      try #require(session.setup.visible == [.builtIn: spaces[0], .external(1): spaces[1]])
      desk.moves = []
    }

    var state: ObserverState {
      ObserverState(
        windows: session.model.spaces.flatMap { space in
          space.windows.map { id in
            WindowSummary(
              id: id, app: id.pid == local.pid ? "Editor" : "Notes", title: "Draft \(id.number)",
              name: desk.tracker.name(of: id),
              space: space.id, active: space.lastFocus == id,
              concealed: session.concealer.concealed[id] != nil,
              overflowed: session.overflowed.contains(id))
          }
        },
        spaces: session.model.spaces.map {
          SpaceSummary(
            id: $0.id, name: $0.name, screen: session.setup.current?.display(of: $0.id),
            shown: session.isShown($0.id), focused: session.model.focusedSpace == $0.id,
            layout: layout)
        }, placement: session.setup.current?.placement,
        comparison: session.comparison.id == nil ? nil : session.comparison)
    }

    func compare(_ request: CompareRequest, minimums: [WindowID: CGSize] = [:])
      throws(CompareRefusal)
    {
      try request.apply(
        to: &session, desktop: desk, config: .defaults, minimums: minimums,
        isFixed: { _ in false }, focused: { self.desk.focused },
        tracker: desk.tracker, isLive: { self.desk.desktopPlacement($0) == .success(true) })
    }

    func layoutPass(_ space: Space, _ screen: ScreenArea) -> LayoutPass {
      LayoutPass(
        space: space, screen: screen.id, role: screen.id == 1 ? .builtIn : .external(1),
        layout: layout, state: SpaceLayoutState(),
        input: LayoutInput(bounds: screen.visible, windows: space.windows, frames: desk.frames))
    }

    func commit(settling: Bool = false) throws -> TransitionResult {
      let selection = try #require(desk.selection)
      return selection.commit(
        to: &session, desktop: desk, settling: settling, current: { self.desk.current },
        prepare: { space, screen in (self.layoutPass(space, screen), self.desk) },
        apply: { _, desk, revealed in
          for id in revealed { #expect(desk.frames[id]?.minX ?? 0 >= 1000) }
        })
    }
  }

  @Test func pendingResizeNeverTransfersToNewFocusLayoutOrLifetime() throws {
    let scene = try Scene(overflow: false)
    func resolve(_ pinned: ResizeTarget?, _ layout: LayoutName = .stack, dragging: WindowID? = nil)
      -> ResizeTarget?
    {
      ResizeTarget.resolve(
        in: scene.session, pinned: pinned, dragging: dragging, layout: layout,
        tracker: scene.desk.tracker)
    }
    let target = try #require(resolve(nil))
    func matches(_ layout: LayoutName = .stack, dragging: WindowID? = nil) -> Bool {
      resolve(target, layout, dragging: dragging) != nil
    }
    #expect(matches())
    #expect(!matches(.track))
    scene.session.model.focus(remote)
    #expect(!matches())
    #expect(matches(dragging: local))
    scene.session.model.focus(local)
    try scene.compare(.toggle)
    #expect(!matches())
    #expect(resolve(nil) == nil)
    scene.session.endComparison(.dismiss, desktop: scene.desk)
    #expect(matches())
    scene.desk.tracker.reconcile(
      pid: local.pid, listed: [local, remote, draft, other], alive: nil, replaced: [local])
    #expect(!matches())
  }

  private func choose(_ target: WindowID, in scene: Scene) throws {
    _ = NSApplication.shared
    let host = OverviewHost(
      frontmost: {
        .init(pid: scene.desk.frontmost, restore: { Issue.record("Restored on commit") })
      }, present: { $0.contentView?.layoutSubtreeIfNeeded() })
    let previews = WindowPreviews(enabled: { false }, currentName: scene.desk.tracker.name)
    let before = scene.session.model
    host.toggle(
      state: scene.state, screens: scene.desk.screens, previews: previews,
      focusedWindow: scene.desk.focused
    ) { scene.desk.selection = $0 }
    let panel = try #require(host.panel)
    panel.picker.query = "Draft \(target.number)"
    #expect(scene.session.model == before && scene.desk.moves.isEmpty)
    let enter = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
        keyCode: 36))
    panel.sendEvent(enter)
    try #require(host.panel == nil && scene.desk.selection?.id == target)
  }

  @Test func inactiveSpaceStackPickRevealsOnlyTheExactMember() throws {
    let scene = try Scene(overflow: false)
    scene.session.model.group(draft, with: other)
    scene.session.model.selectInGroup(other)
    let before = scene.session.model
    let frames = scene.desk.frames
    try choose(draft, in: scene)
    scene.desk.refused = draft
    let failed = try scene.commit()
    #expect(throws: TransitionRefusal.self) { try failed.get() }
    #expect(scene.session.model == before && scene.desk.frames == frames)
    #expect(scene.desk.activated.isEmpty)
    scene.desk.refused = nil
    let report = try scene.commit().get()
    #expect(report.revealed == [draft] && scene.desk.activated == [draft])
    #expect(scene.session.model.focusTarget == draft)
    #expect(scene.session.model.spaces[2].stackGroups.first?.active == draft)
    #expect(scene.session.concealer.concealed[other] != nil && scene.session.overflowed.isEmpty)
    #expect(!scene.desk.moves.contains(other))
  }

  @Test(arguments: [remote, draft])
  func compareBorrowsWithoutNavigatingAndRestoresBothDisplays(_ target: WindowID) throws {
    _ = NSApplication.shared
    let scene = try Scene(overflow: false)
    let desk = scene.desk
    let before = scene.session
    let frames = desk.frames
    let host = CompareHost { panel in
      #expect(!panel.isVisible && panel.styleMask.contains(.nonactivatingPanel))
      panel.contentView?.layoutSubtreeIfNeeded()
    }
    let previews = WindowPreviews(
      enabled: { true }, currentName: desk.tracker.name, preflight: { false },
      capture: { _ in
        Issue.record("Captured without permission")
        return nil
      })
    var pending: CompareRequest?
    func refresh() {
      host.update(scene.state, primaryHeight: 800, previews: previews) { pending = $0 }
    }
    try scene.compare(.toggle)
    refresh()
    let id = try #require(scene.state.comparisonID(on: 1))
    #expect(scene.state.comparisonID(on: 2) == nil)
    let panel = try #require(host.picker)
    let view = try #require(panel.contentView as? NSHostingView<OverviewView>)
    let left = try #require(desk.frames[local])
    #expect(left.maxX <= panel.frame.minX && left.width == panel.frame.width)
    #expect(panel.picker.rows.map(\.id) == [remote, other, draft])
    panel.picker.query = "Draft \(target.number)"
    refresh()
    #expect(host.picker === panel && panel.picker.selection?.id == target)
    view.rootView.choose(try #require(panel.picker.selection))
    try scene.compare(#require(pending))
    refresh()
    let divider = try #require(host.divider)
    #expect(host.picker == nil && panel.contentView == nil && !divider.canBecomeKey)
    #expect(scene.state.comparisonID(on: 1) == id)
    #expect(scene.session.setup == before.setup && scene.session.model == before.model)
    #expect(desk.activated == [target] && desk.frames[target]?.minX == panel.frame.minX)
    if target == remote {
      #expect(desk.reserved == WindowFrame(remote, try #require(frames[remote])))
    } else {
      #expect(desk.reserved == nil && !scene.session.isShown(scene.spaces[2]))
    }
    let handle = try #require(divider.contentView as? DividerView)
    try #require(handle.accessibilityPerformIncrement())
    try scene.compare(#require(pending))
    refresh()
    #expect(host.divider === divider)
    #expect(desk.frames[local]?.width == left.width + CompareDivider.step)
    try scene.compare(.escape(id))
    #expect(scene.session.comparison.id == id && desk.focused == target)
    let beforeExit = scene.session.comparison
    if target == remote {
      let button = CompareButton { pending = .dismiss(id) }
      #if compiler(>=6.4)
        let renderer = ImageRenderer(
          content: button.font(.system(size: 12, weight: .medium))
            .background(.background))
        Attachment.record(try #require(renderer.cgImage), named: "compare-close", as: .png)
      #endif
      button.close()
      try scene.compare(#require(pending))
    } else {
      try scene.compare(.toggle)
    }
    refresh()
    #expect(scene.session.comparison.needsPlacement(after: beforeExit, desktop: desk))
    #expect(host.divider == nil && scene.state.comparisonID(on: 1) == nil)
    #expect(desk.frames == frames && desk.reserved == nil && desk.focused == local)
    #expect(scene.session.model == before.model && scene.session.setup == before.setup)
  }

  @Test func overviewActivationReleasesTheComparisonForPlacement() throws {
    let scene = try Scene(overflow: false)
    let desk = scene.desk
    try scene.compare(.toggle)
    let id = try #require(scene.session.comparison.id)
    try scene.compare(.choose(id, #require(desk.tracker.name(of: draft))))
    let pair = scene.session.comparison
    desk.moves = []
    try choose(remote, in: scene)
    let selection = try #require(desk.selection)
    scene.session.endComparison(.activated(selection.id), desktop: desk)
    _ = try scene.commit().get()
    #expect(desk.focused == remote && scene.session.model.focusTarget == remote)
    #expect(scene.session.comparison.needsPlacement(after: pair, desktop: desk))
  }

  @Test(arguments: [false, true])
  func compareNavigationOutlivesARefusedReturnAndQueuedPanelInput(active: Bool) throws {
    _ = NSApplication.shared
    let scene = try Scene(overflow: false)
    let desk = scene.desk
    desk.focused = remote
    scene.session.model.focus(remote)
    let homes = desk.frames
    let order = desk.saved?.spaces
    let host = CompareHost { $0.contentView?.layoutSubtreeIfNeeded() }
    let previews = WindowPreviews(enabled: { false }, currentName: desk.tracker.name)
    var pending: CompareRequest?
    func refresh() {
      host.update(scene.state, primaryHeight: 800, previews: previews) { pending = $0 }
    }
    func start() throws {
      try scene.compare(.toggle)
      refresh()
      let panel = try #require(host.picker)
      #expect(scene.state.comparisonID(on: 1) == nil && scene.state.comparisonID(on: 2) != nil)
      #expect(desk.screens[1].frame.contains(panel.frame))
      panel.picker.query = "Draft \(local.number)"
      panel.accept(try #require(panel.picker.selection))
      if active {
        try scene.compare(#require(pending))
        refresh()
        #expect(desk.reserved == WindowFrame(local, try #require(homes[local])))
        let handle = try #require(host.divider?.contentView as? DividerView)
        pending = nil
        try #require(handle.accessibilityPerformIncrement())
      }
    }

    try start()
    let delayed = try #require(pending)
    desk.refused = remote
    let destination = scene.spaces[2]
    let (step, rollback) = scene.session.beginAction(
      .showSpace(destination), context: ActionContext(), desktop: desk)
    try #require(step == .show(destination))
    _ = try scene.session.show(destination, raise: true, rollback: rollback, desktop: desk).get()
    refresh()
    #expect(host.picker == nil && host.divider == nil && desk.reserved == nil)
    #expect(scene.state.comparisonID(on: 2) == nil && desk.focused == other)
    #expect(scene.session.pendingComparisonReturns == [remote])
    #expect(desk.saved?.hidden.first { $0.window.id == remote }?.restore == homes[remote])
    #expect(desk.frames[local] == homes[local])

    // The original's Space is now hidden. Retry must park it, not raise it over the destination.
    desk.refused = nil
    let returned = scene.session.endComparison(.interrupted, desktop: desk)
    #expect(returned && scene.session.concealer.concealed[remote]?.restore == homes[remote])
    #expect(desk.focused == other && desk.saved?.spaces == order)
    try start()
    let frames = desk.frames
    try scene.compare(delayed)
    #expect(desk.frames == frames)
    try scene.compare(.toggle)
    refresh()
    #expect(desk.focused == other && desk.saved?.spaces == order)
    #expect(host.picker == nil && host.divider == nil && desk.reserved == nil)
  }

  @Test func compareRefusesAnOriginalThatLeavesNoRoomForSearch() throws {
    let scene = try Scene(overflow: false)
    let frames = scene.desk.frames
    #expect(throws: CompareRefusal.tooNarrow) {
      try scene.compare(.toggle, minimums: [local: CGSize(width: 800, height: 100)])
    }
    #expect(scene.desk.frames == frames && scene.desk.moves.isEmpty)
    #expect(scene.session.comparison.id == nil)
  }

  @Test func delayedCompareToggleNeverStartsOrEndsAComparison() throws {
    let scene = try Scene(overflow: false)
    var gate = ActionAgeGate()
    var reports = 0
    func report(_: String) { reports += 1 }
    let now = ContinuousClock.now
    func toggle(delayed: Bool) {
      let queuedAt = delayed ? now - .milliseconds(1001) : now
      gate.run(queuedAt: queuedAt, now: now, report: report) {
        #expect(throws: Never.self) { try scene.compare(.toggle) }
      }
    }
    toggle(delayed: true)
    #expect(scene.session.comparison.id == nil && reports == 1)
    toggle(delayed: false)
    #expect(scene.session.comparison.id != nil && reports == 1)
    toggle(delayed: true)
    #expect(scene.session.comparison.id != nil && reports == 2)
  }

  @Test func pickerUsesTheOriginalsObservedMinimumForEachChoice() throws {
    let scene = try Scene(overflow: false)
    let desk = scene.desk
    desk.minimumWidths[local] = 600
    try scene.compare(.toggle)
    let id = try #require(scene.session.comparison.id)
    let name = try #require(desk.tracker.name(of: remote))
    let available = 1000 - CGFloat(Configuration.defaultGap * 3) - 600
    let minimums = [
      remote: CGSize(width: available + 1, height: 100),
      other: CGSize(width: available, height: 100),
    ]
    let frames = desk.frames
    let refusals = scene.session.comparisonRefusals(
      for: scene.state.windows, desktop: desk, config: .defaults, minimums: minimums,
      isFixed: { _ in false })
    #expect(refusals == [remote: .tooNarrow])
    #expect(throws: CompareRefusal.tooNarrow) {
      try scene.compare(.choose(id, name), minimums: minimums)
    }
    #expect(desk.frames == frames && desk.reserved == nil && desk.activated.isEmpty)
    try scene.compare(.escape(id))
  }

  @Test func compareRechecksLifetimeAndFitBeforeBorrowing() throws {
    let scene = try Scene(overflow: false)
    let desk = scene.desk
    let minimums = [remote: CGSize(width: 1000, height: 100)]
    try scene.compare(.toggle)
    let id = try #require(scene.session.comparison.id)
    let frames = desk.frames
    let name = try #require(desk.tracker.name(of: remote))
    let refusals = scene.session.comparisonRefusals(
      for: scene.state.windows, desktop: desk, config: .defaults, minimums: minimums,
      isFixed: { $0 == draft })
    #expect(refusals[remote] == .tooNarrow && refusals[other] == nil)
    #expect(refusals[draft] != nil)
    #expect(throws: CompareRefusal.tooNarrow) {
      try scene.compare(.choose(id, name), minimums: minimums)
    }
    desk.tracker.reconcile(
      pid: local.pid, listed: [local, remote, other, draft], alive: nil, replaced: [remote])
    #expect(throws: CompareRefusal.unavailable(remote)) {
      try scene.compare(.choose(id, name))
    }
    #expect(scene.session.comparison.handlesEscape)
    #expect(desk.frames == frames && desk.activated.isEmpty)
    try scene.compare(.escape(id))
    try scene.compare(.toggle)
    try scene.compare(.dismiss(id))
    try scene.compare(.toggle)
    #expect(scene.session.comparison.id == nil && desk.activated == [local, local])
  }

  @Test func staleAndDuplicateRequestsReturnWithoutEffect() throws {
    let scene = try Scene(overflow: false)
    let desk = scene.desk
    try scene.compare(.toggle)
    let id = try #require(scene.session.comparison.id)
    let name = try #require(desk.tracker.name(of: draft))
    try scene.compare(.choose(id, name))
    let pair = scene.session.comparison
    let frames = desk.frames
    let moves = desk.moves
    try scene.compare(.choose(id, name))
    #expect(scene.session.comparison == pair && desk.frames == frames && desk.moves == moves)

    try scene.compare(.toggle)
    #expect(scene.session.comparison.id == nil)
    let ended = (frames: desk.frames, moves: desk.moves, activated: desk.activated)
    for request in [
      CompareRequest.resize(id, CompareDivider.step), .dismiss(id), .escape(id), .choose(id, name),
    ] {
      try scene.compare(request)
    }
    #expect(scene.session.comparison.id == nil)
    #expect(desk.frames == ended.frames && desk.moves == ended.moves)
    #expect(desk.activated == ended.activated && desk.reserved == nil)
  }

  @Test func toggleWithoutFocusKeepsItsRefusal() throws {
    let scene = try Scene(overflow: false)
    scene.desk.focused = nil
    #expect(throws: CompareRefusal.wrongPhase) { try scene.compare(.toggle) }
    #expect(scene.session.comparison.id == nil)
  }

  @Test func toggleWhileAPaneIsStillReturningNamesItBeforeMissingFocus() throws {
    let scene = try Scene(overflow: false)
    let desk = scene.desk
    try scene.compare(.toggle)
    let id = try #require(scene.session.comparison.id)
    try scene.compare(.choose(id, #require(desk.tracker.name(of: draft))))
    desk.refused = draft
    let ended = scene.session.endComparison(.dismiss, desktop: desk)
    #expect(!ended)
    #expect(scene.session.pendingComparisonReturns == [draft])
    desk.focused = nil
    #expect(throws: CompareRefusal.returning(draft)) { try scene.compare(.toggle) }
    #expect(
      CompareRefusal.returning(draft).message { "Notes \($0.number)" }
        == "A window is still being returned: Notes \(draft.number)")
  }

  @Test func refusedPairIsDimmedWhenThePickerReopens() throws {
    let scene = try Scene(overflow: false)
    let desk = scene.desk
    desk.minimumWidths = [local: 600, remote: 500]
    let name = try #require(desk.tracker.name(of: remote))
    try scene.compare(.toggle)
    let id = try #require(scene.session.comparison.id)
    #expect(throws: CompareRefusal.tooNarrow) { try scene.compare(.choose(id, name)) }

    let minimums = desk.applier.learnedMinimums
    try scene.compare(.toggle, minimums: minimums)
    var state = scene.state
    state.comparisonRefusals = scene.session.comparisonRefusals(
      for: state.windows, desktop: desk, config: .defaults, minimums: minimums,
      isFixed: { _ in false })
    let picker = OverviewPicker(state: state, excluding: local)
    let row = try #require(picker.rows.first { $0.id == remote })
    #expect(row.reason == "Too narrow to fit side by side")
    #expect(picker.choosable(row) == nil)
    let next = try #require(scene.session.comparison.id)
    let moves = desk.moves
    #expect(throws: CompareRefusal.tooNarrow) {
      try scene.compare(.choose(next, name), minimums: minimums)
    }
    #expect(desk.moves == moves && scene.session.comparison.id == next)
  }

  @Test func menuResizeMovesThePaneOneStepPerPress() throws {
    let scene = try Scene(overflow: false)
    let desk = scene.desk
    try scene.compare(.toggle)
    let id = try #require(scene.session.comparison.id)
    try scene.compare(.choose(id, #require(desk.tracker.name(of: draft))))
    func width() throws -> CGFloat { try #require(desk.frames[local]).width }
    let start = try width()
    try scene.compare(.resize(id, CompareDivider.step))
    #expect(try width() == start + CompareDivider.step)
    try scene.compare(.resize(id, CompareDivider.step))
    #expect(try width() == start + 2 * CompareDivider.step)
    try scene.compare(.resize(id, -CompareDivider.step))
    #expect(try width() == start + CompareDivider.step)
  }

  @Test func rowChoiceRevealsRemoteOverflowWithoutScreenRecording() throws {
    _ = NSApplication.shared
    let scene = try Scene(overflow: true)
    let desk = scene.desk
    let name = try #require(desk.tracker.name(of: draft))
    desk.tracker.rename(name, to: "Manuscript")
    let before = scene.session
    let host = OverviewHost(
      frontmost: { .init(pid: desk.frontmost, restore: { Issue.record("App never lost focus") }) },
      present: { $0.contentView?.layoutSubtreeIfNeeded() })
    let previews = WindowPreviews(
      enabled: { true }, currentName: desk.tracker.name, preflight: { false },
      capture: { _ in
        Issue.record("Captured without permission")
        return nil
      })
    func open() throws -> OverviewView {
      host.toggle(
        state: scene.state, screens: desk.screens, previews: previews, focusedWindow: desk.focused
      ) { desk.selection = $0 }
      let panel = try #require(host.panel)
      let view = try #require(panel.contentView as? NSHostingView<OverviewView>)
      return view.rootView
    }

    let first = try open()
    #expect(first.picker.rows.map(\.id) == [local, remote, other, draft])
    first.picker.query = "MANUSCRIPT"
    #expect(first.picker.rows.map(\.id) == [draft])
    first.cancel()
    #expect(host.panel == nil && desk.selection == nil)
    #expect(scene.session.model == before.model && scene.session.setup == before.setup)
    #expect(desk.moves.isEmpty && desk.activated.isEmpty)

    let reopened = try open()
    reopened.picker.query = "space 3"
    let picker = reopened.picker
    try #require(picker.rows.map(\.id) == [other, draft])
    #expect(picker.selection?.id == other)
    reopened.choose(picker.rows[1])
    try #require(host.panel == nil && desk.selection?.id == draft)
    _ = try scene.commit().get()
    #expect(desk.activated == [draft] && scene.session.model.focusTarget == draft)
    #expect(
      scene.session.setup.visible == [.builtIn: scene.spaces[0], .external(1): scene.spaces[2]])
    #expect(scene.session.model.spaces.map(\.windows) == before.model.spaces.map(\.windows))
    #expect(scene.session.overflowed == [other] && !desk.moves.contains(local))
  }

  @Test(arguments: [false, true])
  func returnRevealsOnlyTheChosenSpaceOnItsOwnDisplay(overflow: Bool) throws {
    let scene = try Scene(overflow: overflow)
    let order = scene.session.model.spaces.map(\.windows)
    let localFrame = scene.desk.frames[local]
    try choose(draft, in: scene)
    let report = try scene.commit().get()
    #expect(report.revealed.contains(draft))
    #expect(scene.session.model.focusTarget == draft && scene.session.model.previousWindow == local)
    #expect(scene.session.model.spaces.map(\.windows) == order)
    #expect(
      scene.session.setup.visible == [.builtIn: scene.spaces[0], .external(1): scene.spaces[2]])
    #expect(scene.desk.activated == [draft])
    #expect(!scene.desk.moves.contains(local) && scene.desk.frames[local] == localFrame)
    #expect(!scene.session.overflowed.contains(draft))
    #expect(scene.session.concealer.concealed[remote] != nil)
    if overflow {
      #expect(scene.session.overflowed == [other])
      #expect(!scene.desk.moves.contains(other))
    }
  }

  @Test func visibleOverflowReplacesOnlyItsOwnFrontWindow() throws {
    let scene = try Scene(overflow: true)
    _ = try scene.session.show(scene.spaces[2], raise: false, desktop: scene.desk).get()
    scene.session.model.focus(local)
    let before = scene.session.setup
    scene.desk.moves = []
    try choose(draft, in: scene)
    let report = try scene.commit().get()
    #expect(report.revealed == [draft] && report.concealed == [other])
    #expect(scene.session.setup == before && scene.desk.activated == [draft])
    #expect(scene.session.overflowed == [other])
    #expect(!scene.desk.moves.contains(local))
  }

  @Test func shownRemoteWindowNeedsNoSwitchOrMove() throws {
    let scene = try Scene(overflow: false)
    let before = scene.session.setup
    try choose(remote, in: scene)
    _ = try scene.commit().get()
    #expect(scene.desk.activated == [remote] && scene.desk.moves.isEmpty)
    #expect(scene.session.model.focusTarget == remote && scene.session.setup == before)
  }

  enum FocusOrigin: CaseIterable { case populated, empty, unknown }

  @Test(arguments: FocusOrigin.allCases)
  func newerSameAppFocusWinsAfterReturn(_ origin: FocusOrigin) throws {
    let scene = try Scene(overflow: false)
    _ = try scene.session.show(scene.spaces[2], raise: false, desktop: scene.desk).get()
    scene.session.model.focus(other)
    scene.desk.focused = origin == .unknown ? nil : other
    if origin != .populated {
      scene.session.model.remove(local)
      scene.session.model.focusSpace(scene.spaces[0])
      try #require(scene.session.model.focusTarget == nil)
    }
    scene.desk.moves = []
    try choose(other, in: scene)
    scene.desk.focused = draft
    scene.session.model.focus(draft)
    let before = scene.session.model
    guard case .failure(.notPrepared) = try scene.commit() else {
      Issue.record("Overview overrode a newer same-app focus choice")
      return
    }
    #expect(scene.session.model == before && scene.session.model.focusTarget == draft)
    #expect(scene.desk.activated.isEmpty && scene.desk.moves.isEmpty)
  }

  @Test func emptySpaceAllowsSelectionWhenRemoteFocusIsUnchanged() throws {
    let scene = try Scene(overflow: false)
    scene.session.model.remove(local)
    scene.session.model.focusSpace(scene.spaces[0])
    scene.desk.focused = remote
    try #require(scene.session.model.focusTarget == nil)
    try choose(draft, in: scene)
    _ = try scene.commit().get()
    #expect(scene.desk.activated == [draft] && scene.session.model.focusTarget == draft)
  }

  enum FocusRead: CaseIterable {
    case unchanged, renamed, windowless, newer, replacedOrigin, lostWindow, timeout, unknownTimeout
  }

  @Test(arguments: FocusRead.allCases)
  func crossAppReturnRequiresConfirmedFocus(_ read: FocusRead) throws {
    let scene = try Scene(overflow: false)
    let desk = scene.desk
    let target = WindowID(pid: local.pid + 1, number: 3)
    desk.tracker.reconcile(pid: target.pid, listed: [target], alive: nil)
    scene.session.model.adopt(target, into: scene.spaces[0])
    scene.session.model.focus(local)
    if read == .windowless || read == .unknownTimeout { desk.focused = nil }
    let original = try #require(desk.tracker.name(of: local))
    try choose(target, in: scene)
    if read == .renamed {
      let renamed = desk.tracker.rename(original, to: "Project")
      try #require(renamed)
    }
    if read == .unchanged || read == .renamed || read == .windowless {
      _ = try scene.commit().get()
      #expect(desk.activated == [target] && scene.session.model.focusTarget == target)
      return
    }

    desk.focused = read == .lostWindow ? nil : remote
    try #require(scene.session.focus(remote, desktop: desk) == .focused)
    if read == .replacedOrigin {
      desk.tracker.reconcile(
        pid: local.pid, listed: [local, remote, other, draft], alive: nil, replaced: [local])
      try #require(desk.tracker.name(of: local) != original)
      try #require(desk.tracker.name(of: target) == desk.selection?.window.name)
      desk.focused = local
      try #require(scene.session.focus(local, desktop: desk) == .focused)
    }
    let before = scene.session.model
    if read == .timeout || read == .unknownTimeout {
      let _: Result<Void, FrameError> = desk.gate.ask(local.pid) { .failure(.unresponsive) }
      try #require(!desk.gate.isAvailable(local.pid) && desk.gate.isAvailable(target.pid))
    }
    guard case .failure(.notPrepared) = try scene.commit() else {
      Issue.record("Overview displaced a newer choice in the frontmost app")
      return
    }
    #expect(scene.session.model == before)
    #expect(scene.session.model.focusTarget == (read == .replacedOrigin ? local : remote))
    #expect(desk.activated.isEmpty && desk.moves.isEmpty)
  }

  enum Fault: CaseIterable {
    case closed, recycled, newerFocus, otherApp, settling, reveal, lateFocus, lateClose, activation
  }

  @Test(arguments: Fault.allCases)
  func failedChoiceKeepsHistoryAndVisibility(_ fault: Fault) throws {
    let scene = try Scene(overflow: true)
    let desk = scene.desk
    let before = scene.session
    let saved = desk.saved
    let frames = desk.frames
    try choose(draft, in: scene)
    let close = { [unowned desk] in
      _ = desk.tracker.reconcile(pid: local.pid, listed: [local, remote, other], alive: [])
    }
    switch fault {
    case .closed: close()
    case .recycled:
      desk.tracker.reconcile(
        pid: local.pid, listed: [local, remote, other, draft], alive: nil, replaced: [draft])
    case .newerFocus: desk.focused = remote
    case .otherApp: desk.frontmost = local.pid + 1
    case .activation: desk.refusesFocus = true
    case .settling: break
    case .reveal: desk.refused = draft
    case .lateFocus: desk.beforeActivation = { [unowned desk] in desk.focused = remote }
    case .lateClose: desk.beforeActivation = close
    }
    let result = try scene.commit(settling: fault == .settling)
    switch (fault, result) {
    case (.settling, .failure(.settling)): break
    case (.reveal, .failure(.failed(let failure))): #expect(failure.step == .reveal)
    case (.lateClose, .failure(.failed(let failure))), (.lateFocus, .failure(.failed(let failure))),
      (.activation, .failure(.failed(let failure))):
      #expect(desk.failedMoves == 1)
      #expect(failure.step == .focus && failure.stranded.isEmpty)
    case (.closed, .failure(.notPrepared)), (.recycled, .failure(.notPrepared)),
      (.newerFocus, .failure(.notPrepared)), (.otherApp, .failure(.notPrepared)):
      #expect(desk.moves.isEmpty)
    default: Issue.record("Unexpected outcome: \(result)")
    }
    #expect(desk.activated.isEmpty)
    #expect(scene.session.model == before.model && scene.session.setup == before.setup)
    #expect(scene.session.overflowed == before.overflowed)
    #expect(scene.session.placedFrames == before.placedFrames)
    #expect(scene.session.concealer.concealed == before.concealer.concealed)
    #expect(desk.frames == frames && desk.saved == saved)
  }
}
