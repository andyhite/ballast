import BallastCore
import CoreGraphics
import Testing

/// A client that enforces minimum widths or rounds its size down to character cells.
private struct ClampClient: ConcealClient {
  let base: ScriptedClient
  let minWidth: [WindowID: CGFloat]
  var stepped: Set<WindowID> = []
  func frame(of window: WindowID) -> Result<CGRect, FrameError> { base.frame(of: window) }
  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    var landed = target
    landed.size.width = max(target.width, minWidth[window] ?? 0)
    if stepped.contains(window) {
      landed.size.width = (landed.width / 10).rounded(.down) * 10
      landed.size.height = (landed.height / 20).rounded(.down) * 20
    }
    return base.setFrame(landed, current: current, of: window)
  }
  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> { base.isMinimized(window) }
}

@Suite struct CompareBorrowTests {
  private let fixture = SpaceTransitionTests()
  private let first = WindowID(pid: 10, number: 1)
  private let sibling = WindowID(pid: 10, number: 2)
  private let hidden = WindowID(pid: 20, number: 1)
  private let remote = WindowID(pid: 30, number: 1)
  private let neighbor = WindowID(pid: 30, number: 2)

  private func stored(_ desktop: ScriptedDesktop) throws -> Set<WindowID> {
    Set(try desktop.store.load().hidden.map(\.window.id))
  }

  @Test func eachPaneIsRecoverableOnDiskBeforeItsFirstWrite() throws {
    var (spaces, desktop) = try fixture.start()
    let original = desktop.client.frames
    let store = desktop.store
    var seen: Set<WindowID> = []
    desktop.client.beforeWrite = { id in
      let records = try? store.load().hidden
      #expect(records?.first { $0.window.id == id }?.restore == original[id])
      seen.insert(id)
    }
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    #expect(seen == [first, remote])
  }

  @Test func remotePartnerKeepsItsPlateAndAdjacentSpacesAreNotRetiled() throws {
    var (spaces, desktop) = try fixture.start()
    spaces.model.adopt(neighbor, into: fixture.three)
    desktop.client.frames[neighbor] = CGRect(x: 1100, y: 300, width: 300, height: 200)
    let frames = desktop.client.frames
    let model = spaces.model
    let source = try #require(frames[remote])
    try spaces.startComparison(focused: first, desktop: desktop)
    let mark = desktop.client.moved.count
    let split = try spaces.selectComparison(remote, desktop: desktop)
    #expect(desktop.reserved.last == WindowFrame(remote, source))
    #expect(
      desktop.client.frames[first] == split.left && desktop.client.frames[remote] == split.right)
    let live = desktop.client.frames
    let (states, placed) = (spaces.layoutStates, spaces.placedFrames)
    for (key, area, windows) in [
      (fixture.one, desktop.screens[0], [first, sibling]),
      (fixture.three, desktop.screens[1], [remote, neighbor]),
    ] {
      let space = try #require(spaces.model.space(key))
      let pass = LayoutPass(
        space: space, screen: area.id, role: area.id == 1 ? .builtIn : .external(1),
        layout: .stack, state: SpaceLayoutState(),
        input: LayoutInput(bounds: area.visible, windows: windows))
      _ = spaces.place(pass, desktop: desktop) { _ in
        Issue.record("A comparison Space must not be retiled")
      }
      #expect(desktop.client.frames == live)
    }
    _ = try spaces.showShown(desktop: desktop).get()
    #expect(desktop.client.frames == live)
    #expect(spaces.layoutStates == states && spaces.placedFrames == placed)
    #expect(desktop.client.moved[mark...].allSatisfy { $0 != sibling && $0 != neighbor })
    #expect(try stored(desktop).isSuperset(of: [first, remote]))
    let ended = spaces.endComparison(.dismiss, desktop: desktop)
    #expect(ended && spaces.comparison.phase == .idle)
    #expect(desktop.reserved.last == .some(nil))
    #expect(desktop.client.frames == frames && spaces.model == model)
    #expect(try stored(desktop) == [hidden, WindowID(pid: 20, number: 2)])
  }

  /// A is selected, B is parked and C has its own tile beside the group.
  private func grouped() throws -> (SpaceSession, ScriptedDesktop, WindowID) {
    var (spaces, desktop) = try fixture.start()
    let third = WindowID(pid: 40, number: 1)
    desktop.client.frames[third] = CGRect(x: 100, y: 200, width: 600, height: 400)
    spaces.model.adopt(third, into: fixture.one)
    spaces.model.group(sibling, with: first)
    spaces.model.focus(first)
    _ = try spaces.showShown(desktop: desktop).get()
    try #require(spaces.concealer.concealed[sibling] != nil)
    return (spaces, desktop, third)
  }

  enum Leave: CaseIterable {
    case dismiss, focusKey, appBar, click, overview, navigate, interrupted, retried, crash
  }

  @Test(arguments: Leave.allCases)
  func inactiveGroupMemberReparksDirectlyOnEveryExit(_ leave: Leave) throws {
    var (spaces, desktop, third) = try grouped()
    let parked = try #require(desktop.client.frames[sibling])
    let logical = try #require(spaces.concealer.concealed[sibling]?.restore)
    let context = ActionContext(
      frames: [
        WindowFrame(first, CGRect(x: 0, y: 0, width: 500, height: 800)),
        WindowFrame(third, CGRect(x: 500, y: 0, width: 500, height: 800)),
      ])
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(sibling, desktop: desktop)
    let saved = try desktop.store.load()
    let crashed = try #require(saved.hidden.first { $0.window.id == sibling })
    #expect(crashed.restore == logical)
    let mark = desktop.client.moved.count
    switch leave {
    case .dismiss:
      let token = try #require(spaces.comparison.id)
      try spaces.updateComparison(.dismiss, id: token, desktop: desktop)
    case .focusKey, .appBar:
      let (step, _) = spaces.beginAction(
        leave == .focusKey ? .focus(.right) : .focusWindow(third), context: context,
        desktop: desktop)
      #expect(step == .focus(third))
    case .click:
      desktop.comparisonFocus = third
      spaces.endComparisonIfFocusMoved(desktop: desktop)
    case .overview: spaces.endComparison(.activated(third), desktop: desktop)
    case .navigate: spaces.endComparison(.navigate(fixture.three), desktop: desktop)
    case .interrupted, .retried:
      spaces.interruptComparison(desktop: desktop)
      if leave == .retried {
        desktop.client.writes[sibling] = 0
        let ended = spaces.endComparison(.interrupted, desktop: desktop)
        #expect(!ended && spaces.pendingComparisonReturns == [sibling])
        desktop.client.writes = [:]
      }
      spaces.endComparison(.interrupted, desktop: desktop)
    case .crash:
      var recovery = Recovery(saved)
      var fresh = Concealer()
      let taken = recovery.retry(
        live: { _ in true }, now: 0, force: true, concealer: &fresh,
        screens: desktop.screens, client: desktop.client)
      #expect(taken[sibling] == true && fresh.concealed[sibling]?.restore == logical)
      #expect(desktop.client.frames[sibling] == parked)
      return
    }
    #expect(spaces.comparison.phase == .idle)
    #expect(desktop.client.moved[mark...].filter { $0 == sibling }.count == 1)
    #expect(desktop.client.frames[sibling] == parked)
    #expect(spaces.concealer.concealed[sibling]?.restore == logical)
    #expect(try stored(desktop).contains(sibling))
    #expect(spaces.model.space(fixture.one)?.stackGroups.first?.active == first)
  }

  @Test func sameDisplayAndHiddenPartnersReserveNoPlate() throws {
    var (spaces, desktop) = try fixture.start()
    let parked = try #require(desktop.client.frames[hidden])
    let logical = try #require(spaces.concealer.concealed[hidden]?.restore)
    try spaces.startComparison(focused: first, desktop: desktop)
    let pair = try spaces.selectComparison(sibling, desktop: desktop)
    #expect(desktop.client.frames[first] == pair.left)
    #expect(desktop.client.frames[sibling] == pair.right)
    let resized = try spaces.resizeComparison(by: 50, desktop: desktop)
    #expect(resized.dividerX == pair.dividerX + 50)
    #expect(desktop.client.frames[first] == resized.left)
    #expect(desktop.client.frames[sibling] == resized.right)
    #expect(desktop.reserved.isEmpty)
    var ended = spaces.endComparison(.dismiss, desktop: desktop)
    #expect(ended)
    try spaces.startComparison(focused: first, desktop: desktop)
    let split = try spaces.selectComparison(hidden, desktop: desktop)
    #expect(desktop.reserved.isEmpty && spaces.concealer.concealed[hidden] == nil)
    let report = try spaces.showShown(desktop: desktop).get()
    #expect(!report.concealed.contains(hidden) && desktop.client.frames[hidden] == split.right)
    #expect(!spaces.isShown(fixture.two))
    #expect(try stored(desktop).contains(hidden))
    ended = spaces.endComparison(.dismiss, desktop: desktop)
    #expect(ended && spaces.comparison.phase == .idle)
    #expect(spaces.concealer.concealed[hidden]?.restore == logical)
    #expect(desktop.client.frames[hidden] == parked && !spaces.isShown(fixture.two))
  }

  @Test(arguments: [false, true], [false, true])
  func handChangesEndCompareButPlacementEchoesDoNot(resize: Bool, onRight: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let home = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    let token = try #require(spaces.comparison.id)
    spaces.checkComparisonPanes(first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    spaces.checkComparisonPanes(desktop: desktop)
    try spaces.resizeComparison(by: 40, desktop: desktop)
    let writes = desktop.client.moved
    for pane in [remote, first, remote] {
      spaces.checkComparisonPanes(pane, desktop: desktop)
    }
    #expect(spaces.comparison.id == token && desktop.client.moved == writes)

    let pane = onRight ? remote : first
    if resize {
      desktop.client.frames[pane]?.size.width -= 25
    } else {
      desktop.client.frames[pane]?.origin.x += onRight ? -30 : 30
    }
    spaces.checkComparisonPanes(pane, desktop: desktop)
    #expect(spaces.comparison.phase == .idle && desktop.client.frames == home)
    #expect(desktop.reserved.last == .some(nil) && desktop.activated == [remote])
    #expect(try stored(desktop).isDisjoint(with: [first, remote]))
  }

  @Test(arguments: [false, true])
  func replacementDoesNotInheritABorrowedReturn(afterRestart: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    var tracker = WindowTracker()
    tracker.reconcile(pid: hidden.pid, listed: [hidden], alive: nil)
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(hidden, desktop: desktop)
    var recovery = Recovery()
    if afterRestart {
      recovery = Recovery(try desktop.store.load())
      let setup = spaces.setup
      spaces = SpaceSession(model: spaces.model)
      spaces.setup = setup
      desktop.client.unreadable = [hidden]
      _ = spaces.retryRecovery(&recovery, now: 0, settling: false, desktop: desktop)
      desktop.client.unreadable = []
    }
    let incoming = CGRect(x: 203, y: 91, width: 460, height: 310)
    desktop.client.frames[hidden] = incoming
    let delta = tracker.reconcile(pid: hidden.pid, listed: [hidden], alive: nil, replaced: [hidden])
    spaces.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: desktop.key)
    spaces.endComparison(.interrupted, desktop: desktop)
    _ = spaces.retryRecovery(&recovery, now: 10, settling: false, desktop: desktop)
    _ = try spaces.showShown(desktop: desktop).get()
    _ = try spaces.show(fixture.two, raise: false, desktop: desktop).get()
    #expect(desktop.client.frames[hidden] == incoming)
  }

  @Test func refusalsBeforeAnyMoveLeaveThePicker() throws {
    var (spaces, desktop) = try fixture.start()
    let frames = desktop.client.frames
    desktop.failSaves = true
    #expect(throws: CompareRefusal.unavailable(first)) {
      try spaces.startComparison(focused: first, desktop: desktop)
    }
    #expect(spaces.comparison.phase == .idle)
    desktop.failSaves = false
    desktop.displaysChange = true
    #expect(throws: CompareRefusal.unavailable(first)) {
      try spaces.startComparison(focused: first, desktop: desktop)
    }
    #expect(spaces.comparison.phase == .idle)
    desktop.displaysChange = false
    desktop.unconcealable = [first]
    #expect(throws: CompareRefusal.unavailable(first)) {
      try spaces.startComparison(focused: first, desktop: desktop)
    }
    desktop.unconcealable = []
    #expect(desktop.client.frames == frames && desktop.reserved.isEmpty)

    try spaces.startComparison(focused: first, desktop: desktop)
    let picker = spaces.comparison.phase
    func intact() { #expect(spaces.comparison.phase == picker) }
    desktop.failSaves = true
    #expect(throws: CompareRefusal.unavailable(hidden)) {
      try spaces.selectComparison(hidden, desktop: desktop)
    }
    intact()
    desktop.failSaves = false
    #expect(throws: CompareRefusal.tooNarrow) {
      try spaces.selectComparison(
        sibling, desktop: desktop, minimums: [sibling: CGSize(width: 990, height: 100)])
    }
    intact()
    desktop.client.minimized = [sibling]
    #expect(throws: CompareRefusal.notOnDesktop(sibling)) {
      try spaces.selectComparison(sibling, desktop: desktop)
    }
    intact()
    desktop.client.minimized = []
    desktop.hiddenApps = [hidden.pid]
    #expect(throws: CompareRefusal.notOnDesktop(hidden)) {
      try spaces.selectComparison(hidden, desktop: desktop)
    }
    intact()
    desktop.hiddenApps = []
    desktop.fullscreen = [remote]
    #expect(throws: CompareRefusal.notOnDesktop(remote)) {
      try spaces.selectComparison(remote, desktop: desktop)
    }
    intact()
    desktop.fullscreen = []
    desktop.client.minimizedRejected = [sibling]
    #expect(throws: CompareRefusal.unavailable(sibling)) {
      try spaces.selectComparison(sibling, desktop: desktop)
    }
    desktop.client.minimizedRejected = []
    spaces.remove(sibling)
    #expect(throws: CompareRefusal.unavailable(sibling)) {
      try spaces.selectComparison(sibling, desktop: desktop)
    }
    intact()
    #expect(spaces.concealer.concealed[hidden] != nil)
  }

  @Test func pickerReusesRefusalsUntilEligibilityChangesAndRechecksSelection() throws {
    var (spaces, desktop) = try fixture.start()
    try spaces.startComparison(focused: first, desktop: desktop)
    var cache = ComparePickerCache()
    var reads: [WindowID] = []
    desktop.client.onRead = { reads.append($0) }
    desktop.placement = {
      reads.append($0)
      return .success(true)
    }
    var title = "Editor"
    var minimums = [remote: CGSize(width: 1000, height: 200)]
    func snapshot() -> [WindowID: CompareRefusal] {
      let windows = spaces.model.spaces.flatMap { space in
        space.windows.map { WindowSummary(id: $0, app: "App", title: title, space: space.id) }
      }
      return cache.refusals(
        for: windows, in: spaces, originalFrame: desktop.client.frames[first], desktop: desktop,
        config: .defaults, minimums: minimums,
        isFixed: {
          reads.append($0)
          return false
        })
    }
    cache.observeVisibility([first, sibling, remote])
    let initial = snapshot()
    #expect(initial == [remote: .tooNarrow])
    #expect(reads.contains(first) && reads.contains(remote))
    reads.removeAll()
    cache.observeVisibility([first, sibling, remote, neighbor])
    #expect(snapshot() == initial)
    title = "Edited"
    #expect(snapshot() == initial)
    #expect(reads.isEmpty)

    minimums = [:]
    #expect(snapshot().isEmpty)
    spaces.model.adopt(neighbor, into: fixture.three)
    #expect(snapshot()[neighbor] == .unavailable(neighbor))
    desktop.client.frames[neighbor] = desktop.client.frames[remote]
    spaces.model.move(neighbor, to: fixture.one)
    #expect(snapshot()[neighbor] == nil)
    desktop.client.minimized.insert(neighbor)
    cache.observeVisibility([first, sibling, remote])
    #expect(snapshot()[neighbor] == .notOnDesktop(neighbor))
    spaces.remove(neighbor)
    #expect(snapshot().isEmpty)

    desktop.hiddenApps.insert(remote.pid)
    cache.invalidate()
    #expect(snapshot()[remote] == .notOnDesktop(remote))
    desktop.hiddenApps.remove(remote.pid)
    cache.invalidate()
    #expect(snapshot().isEmpty)
    desktop.client.frames[first]?.origin.x += 1
    reads.removeAll()
    #expect(snapshot().isEmpty)
    #expect(reads.contains(first) && reads.contains(remote))
    spaces.checkComparisonPanes(desktop: desktop)
    #expect(spaces.comparison.phase == .idle)

    try spaces.startComparison(focused: first, desktop: desktop)
    #expect(snapshot().isEmpty)
    reads.removeAll()
    desktop.client.frameTimeouts.insert(remote)
    #expect(throws: CompareRefusal.unavailable(remote)) {
      try spaces.selectComparison(remote, desktop: desktop)
    }
    #expect(Set(reads) == [first, remote])
  }

  @Test func duplicateRowsShareTheOriginalsRefusal() throws {
    var (spaces, desktop) = try fixture.start()
    try spaces.startComparison(focused: first, desktop: desktop)
    desktop.client.minimized.insert(first)
    let row = WindowSummary(id: remote, app: "Editor", space: fixture.three)
    let refusals = spaces.comparisonRefusals(
      for: [row, row], desktop: desktop, config: .defaults, minimums: [:], isFixed: { _ in false })
    #expect(refusals == [remote: .notOnDesktop(first)])
  }

  @Test func acceptanceUsesTheFreshRemoteFrame() throws {
    var (spaces, desktop) = try fixture.start()
    try spaces.startComparison(focused: first, desktop: desktop)
    let fresh = CGRect(x: 1150.5, y: 90, width: 640, height: 410)
    desktop.client.frames[remote] = fresh
    try spaces.selectComparison(remote, desktop: desktop)
    #expect(desktop.reserved.last == WindowFrame(remote, fresh))
  }

  @Test func failuresAfterMovesRollBothBackAndDropThePlate() throws {
    var (spaces, desktop) = try fixture.start()
    let frames = desktop.client.frames
    func rolledBack() {
      #expect(spaces.comparison.phase == .idle && spaces.pendingComparisonReturns.isEmpty)
      #expect(desktop.client.frames == frames)
    }
    for partner in [sibling, remote, hidden] {
      try spaces.startComparison(focused: first, desktop: desktop)
      desktop.client.writes[partner] = 0
      #expect(throws: CompareRefusal.unavailable(partner)) {
        try spaces.selectComparison(partner, desktop: desktop)
      }
      if partner == remote { #expect(desktop.reserved.last == .some(nil)) }
      rolledBack()
      desktop.client.writes = [:]
    }

    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    desktop.client.writes[first] = 0
    #expect(throws: CompareRefusal.unavailable(first)) {
      try spaces.resizeComparison(by: 50, desktop: desktop)
    }
    #expect(desktop.reserved.last == .some(nil))
    desktop.client.writes = [:]
    #expect(spaces.pendingComparisonReturns == [first])
    let ended = spaces.endComparison(.dismiss, desktop: desktop)
    #expect(ended)
    rolledBack()
  }

  @Test(arguments: [true, false])
  func refusedRevealPreservesRecoveryAcrossRestart(crashBeforeReveal: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let original = try #require(spaces.concealer.concealed[hidden])
    let store = desktop.store
    try spaces.startComparison(focused: first, desktop: desktop)
    var beforeReveal: RecoveryState?
    desktop.client.beforeWrite = { id in
      if id == hidden { beforeReveal = try? store.load() }
    }
    desktop.client.writes[hidden] = 0
    #expect(throws: CompareRefusal.unavailable(hidden)) {
      try spaces.selectComparison(hidden, desktop: desktop)
    }
    desktop.client.beforeWrite = nil
    desktop.client.writes = [:]
    #expect(spaces.concealer.concealed[hidden] == original)
    let saved = try crashBeforeReveal ? #require(beforeReveal) : store.load()
    #expect(saved.hidden.first { $0.window.id == hidden }?.parked == desktop.client.frames[hidden])
    var recovery = Recovery(saved)
    var fresh = Concealer()
    let unresolved = recovery.revealAll(
      live: { _ in true }, now: 0, concealer: &fresh,
      screens: desktop.screens, client: desktop.client)
    #expect(unresolved.isEmpty && desktop.client.frames[hidden] == original.restore)
  }

  @Test func unverifiedPartnerAfterRevealCanBeParkedOnRetry() throws {
    var (spaces, desktop) = try fixture.start()
    let original = try #require(spaces.concealer.concealed[hidden])
    try spaces.startComparison(focused: first, desktop: desktop)
    desktop.client.blindAfterMove = [hidden]
    #expect(throws: CompareRefusal.unavailable(hidden)) {
      try spaces.selectComparison(hidden, desktop: desktop)
    }
    #expect(spaces.pendingComparisonReturns == [hidden])
    let saved = try desktop.store.load()
    #expect(saved.hidden.first { $0.window.id == hidden }?.restore == original.restore)
    desktop.client.blindAfterMove = []
    desktop.client.frameTimeouts = []
    let returned = spaces.endComparison(.interrupted, desktop: desktop)
    #expect(returned && spaces.concealer.concealed[hidden] == original)
  }

  @Test func userMinimizeAfterRevealIsNotBallastsToUndo() throws {
    var (spaces, desktop) = try fixture.start()
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(hidden, desktop: desktop)
    desktop.client.minimized.insert(hidden)
    var recovery = Recovery(try desktop.store.load())
    var fresh = Concealer()
    let unresolved = recovery.revealAll(
      live: { _ in true }, now: 0, concealer: &fresh,
      screens: desktop.screens, client: desktop.client)
    #expect(unresolved == [hidden] && desktop.client.minimized == [hidden])
    let ended = spaces.endComparison(.dismiss, desktop: desktop)
    #expect(!ended && spaces.pendingComparisonReturns == [hidden])
    desktop.client.minimized.remove(hidden)
    let retried = spaces.endComparison(.interrupted, desktop: desktop)
    #expect(retried && spaces.concealer.concealed[hidden] != nil)
  }

  private func clamping(_ scripted: ScriptedDesktop, _ minimums: [WindowID: CGFloat])
    -> TestDesktop<ClampClient>
  {
    TestDesktop(
      ClampClient(base: scripted.client, minWidth: minimums), screens: scripted.screens)
  }

  @Test(arguments: [false, true])
  func steppedWindowsStayInsideTheirPanesThroughResize(widePartner: Bool) throws {
    var (spaces, scripted) = try fixture.start()
    let homes = scripted.client.frames
    let client = ClampClient(
      base: scripted.client, minWidth: widePartner ? [remote: 550] : [:],
      stepped: widePartner ? [first] : [first, remote])
    let desktop = TestDesktop(client, screens: scripted.screens)
    let picker = try spaces.startComparison(focused: first, desktop: desktop)
    let left = try #require(scripted.client.frames[first])
    #expect(left.origin == picker.left.origin && left.width < picker.left.width)
    #expect(left.height < picker.left.height)
    let pair = try spaces.selectComparison(remote, desktop: desktop)
    let resized = try spaces.resizeComparison(by: -37, desktop: desktop)
    #expect(resized.dividerX == pair.dividerX - 37)
    for (id, pane) in [(first, resized.left), (remote, resized.right)] {
      let frame = try #require(scripted.client.frames[id])
      #expect(frame.origin == pane.origin && pane.contains(frame))
      if client.stepped.contains(id) {
        #expect(frame.width < pane.width && frame.height < pane.height)
      }
    }
    spaces.checkComparisonPanes(desktop: desktop)
    #expect(spaces.comparison.id != nil)
    spaces.endComparison(.dismiss, desktop: desktop)
    #expect(spaces.comparison.phase == .idle && scripted.client.frames == homes)
  }

  @Test func anOversizeHeightRefusesThePairAndRestoresBothWindows() throws {
    var (spaces, desktop) = try fixture.start()
    let homes = desktop.client.frames
    let picker = try spaces.startComparison(focused: first, desktop: desktop)
    var tall = picker.right
    tall.size.height += 1
    desktop.client.redirectNext[remote] = tall
    #expect(throws: CompareRefusal.tooShort) {
      try spaces.selectComparison(remote, desktop: desktop)
    }
    #expect(spaces.comparison.phase == .idle && desktop.client.frames == homes)
    let minimums = desktop.applier.learnedMinimums
    #expect(minimums[remote] == CGSize(width: 0, height: tall.height))
    try spaces.startComparison(focused: first, desktop: desktop, minimums: minimums)
    let moves = desktop.client.moved
    #expect(throws: CompareRefusal.tooShort) {
      try spaces.selectComparison(remote, desktop: desktop, minimums: minimums)
    }
    #expect(desktop.client.moved == moves && spaces.comparison.handlesEscape)
  }

  @Test(arguments: [-300, 300])
  func aFeasibleDragStopsAtTheMinimumAndThenStopsWriting(delta: CGFloat) throws {
    var (spaces, scripted) = try fixture.start()
    let desktop = clamping(scripted, [first: 450, remote: 450])
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    let bounded = try spaces.resizeComparison(by: delta, desktop: desktop)
    #expect(bounded.left.width == (delta < 0 ? 450 : 526))
    #expect(bounded.right.width == (delta < 0 ? 526 : 450))
    #expect(scripted.client.frames[first] == bounded.left)
    #expect(scripted.client.frames[remote] == bounded.right)
    let writes = scripted.client.moved.count
    let again = try spaces.resizeComparison(by: delta, desktop: desktop)
    #expect(again == bounded && scripted.client.moved.count == writes)
    #expect(spaces.comparison.reservedSource != nil)
  }

  @Test(arguments: [0, Configuration.defaultGap], [true, false])
  func firstUseFitsEitherPaneWithoutOverlap(gap: Int, widerLeft: Bool) throws {
    var config = Configuration.defaults
    config.innerGap = gap
    config.outerGap = gap
    let room = 1000 - CGFloat(gap * 3)
    let wide = gap == 0 ? room / 2 + 1 : 600
    for partner in [sibling, remote, hidden] {
      var (spaces, scripted) = try fixture.start()
      let homes = scripted.client.frames
      let desktop = clamping(scripted, [widerLeft ? first : partner: wide])
      let picker = try spaces.startComparison(focused: first, desktop: desktop, config: config)
      #expect(scripted.client.frames[first] == picker.left)
      #expect(picker.left.width == (widerLeft ? wide : room / 2))
      #expect(picker.right.minX - picker.left.maxX == CGFloat(gap))
      let split = try spaces.selectComparison(partner, desktop: desktop, config: config)
      #expect(split.left.width == (widerLeft ? wide : room - wide))
      #expect(split.right.width == room - split.left.width)
      #expect(split.right.minX - split.left.maxX == CGFloat(gap))
      #expect(scripted.client.frames[first] == split.left)
      #expect(scripted.client.frames[partner] == split.right)
      let writes = scripted.client.moved.count
      let bounded = try spaces.resizeComparison(by: widerLeft ? -10 : 10, desktop: desktop)
      #expect(bounded == split && scripted.client.moved.count == writes)
      let ended = spaces.endComparison(.dismiss, desktop: desktop)
      #expect(ended && scripted.client.frames == homes)
    }
  }

  @Test func impossibleReadbacksRestoreTheOriginalFrames() throws {
    var (spaces, scripted) = try fixture.start()
    let homes = scripted.client.frames
    let desktop = clamping(scripted, [first: 600, remote: 500])
    #expect(throws: CompareRefusal.tooNarrow) {
      try spaces.startComparison(
        focused: first, desktop: desktop, pickerMinimum: CGSize(width: 400, height: 180))
    }
    #expect(spaces.comparison.phase == .idle && scripted.client.frames == homes)
    try spaces.startComparison(focused: first, desktop: desktop)
    #expect(throws: CompareRefusal.tooNarrow) {
      try spaces.selectComparison(remote, desktop: desktop)
    }
    #expect(spaces.comparison.phase == .idle && scripted.client.frames == homes)
    #expect(desktop.reserved.last == .some(nil) && desktop.activated.isEmpty)
  }

  @Test func aRefusedWidePartnerCannotMoveEitherWindowOnTheSecondChoice() throws {
    var (spaces, scripted) = try fixture.start()
    let desktop = clamping(scripted, [first: 600, remote: 500])
    let homes = scripted.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    #expect(throws: CompareRefusal.tooNarrow) {
      try spaces.selectComparison(remote, desktop: desktop)
    }
    #expect(scripted.client.frames == homes && spaces.comparison.phase == .idle)

    let minimums = desktop.applier.learnedMinimums
    try spaces.startComparison(focused: first, desktop: desktop, minimums: minimums)
    let row = WindowSummary(id: remote, app: "Editor", space: fixture.three)
    let refusals = spaces.comparisonRefusals(
      for: [row], desktop: desktop, config: .defaults, minimums: minimums, isFixed: { _ in false })
    #expect(refusals[remote] == .tooNarrow)
    scripted.client.beforeWrite = { _ in Issue.record("A refused choice moved a window") }
    #expect(throws: CompareRefusal.tooNarrow) {
      try spaces.selectComparison(remote, desktop: desktop, minimums: minimums)
    }
    #expect(spaces.comparison.handlesEscape)
  }

  @Test func onePointPositionErrorCannotCrossTheDivider() throws {
    var (spaces, desktop) = try fixture.start()
    var config = Configuration.defaults
    config.innerGap = 0
    let homes = desktop.client.frames
    let picker = try spaces.startComparison(focused: first, desktop: desktop, config: config)
    desktop.client.redirectNext[remote] = picker.right.offsetBy(dx: -1, dy: 0)
    #expect(throws: CompareRefusal.unavailable(remote)) {
      try spaces.selectComparison(remote, desktop: desktop, config: config)
    }
    #expect(spaces.comparison.phase == .idle && desktop.client.frames == homes)
    #expect(desktop.reserved.last == .some(nil))
  }

  @Test func aRefusedReturnKeepsOnlyTheFailedSideAndRetries() throws {
    var (spaces, desktop) = try fixture.start()
    let frames = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(sibling, desktop: desktop)
    desktop.client.writes[first] = 0
    var ended = spaces.endComparison(.dismiss, desktop: desktop)
    #expect(!ended)
    guard case .returning(let plan) = spaces.comparison.phase else {
      Issue.record("Expected a pending return")
      return
    }
    #expect(plan.original?.window == first && plan.borrowed?.window == sibling)
    #expect(spaces.pendingComparisonReturns == [first])
    let pending = try stored(desktop)
    #expect(pending.contains(first) && !pending.contains(sibling))
    #expect(desktop.client.frames[sibling] == frames[sibling])
    desktop.client.writes = [:]
    ended = spaces.endComparison(.dismiss, desktop: desktop)
    #expect(ended && spaces.comparison.phase == .idle && spaces.pendingComparisonReturns.isEmpty)
    #expect(desktop.client.frames == frames)
    #expect(try !stored(desktop).contains(first))
  }

  @Test(arguments: [true, false])
  func removingOneWindowThenEndingRestoresTheSurvivor(removeStarter: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let frames = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    let (gone, kept) = removeStarter ? (first, remote) : (remote, first)
    spaces.remove(gone)
    desktop.client.frames[gone] = nil
    let ended = spaces.endComparison(.dismiss, desktop: desktop)
    #expect(ended && spaces.comparison.phase == .idle)
    #expect(desktop.reserved.last == .some(nil))
    #expect(desktop.client.frames[kept] == frames[kept])
    #expect(try stored(desktop).isDisjoint(with: [gone, kept]))
  }

  @Test func crashRecoveryRestoresReachableWindowsAndReparksTheHiddenOne() throws {
    var (spaces, desktop) = try fixture.start()
    let frames = desktop.client.frames
    let logical = try #require(spaces.concealer.concealed[hidden]?.restore)
    let other = WindowID(pid: 20, number: 2)
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(hidden, desktop: desktop)
    // Crash: a new process finds the saved records and every window still reachable.
    var recovery = Recovery(try desktop.store.load())
    var concealer = Concealer()
    desktop.client.writes[hidden] = 0
    var taken = recovery.retry(
      live: { _ in true }, now: 0, force: true, concealer: &concealer, screens: desktop.screens,
      client: desktop.client)
    #expect(taken.keys.contains(first) && taken.keys.contains(other) && taken[hidden] == nil)
    #expect(recovery.leftover.hidden.map(\.window.id) == [hidden])
    #expect(desktop.client.frames[first] == frames[first])
    desktop.client.writes = [:]
    taken = recovery.retry(
      live: { _ in true }, now: 0, force: true, concealer: &concealer, screens: desktop.screens,
      client: desktop.client)
    #expect(taken.keys.contains(hidden) && recovery.leftover.hidden.isEmpty)
    #expect(concealer.concealed[hidden]?.restore == logical)
    #expect(desktop.client.frames[hidden] == frames[hidden])
  }
}
