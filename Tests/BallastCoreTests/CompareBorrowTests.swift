import BallastCore
import CoreGraphics
import Testing

/// Windows refuse to be narrower than `minWidth`: the write succeeds, the readback is wider.
private struct ClampClient: ConcealClient {
  let base: ScriptedClient
  let minWidth: CGFloat
  func frame(of window: WindowID) -> Result<CGRect, FrameError> { base.frame(of: window) }
  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    var clamped = target
    clamped.size.width = max(target.width, minWidth)
    return base.setFrame(clamped, current: current, of: window)
  }
  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> { base.isMinimized(window) }
  func unminimize(_ window: WindowID) -> Result<Void, FrameError> { base.unminimize(window) }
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
        space: space, screen: area.id, layout: .stack, state: SpaceLayoutState(),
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
    #expect(throws: CompareRefusal.unavailable(sibling)) {
      try spaces.selectComparison(sibling, desktop: desktop)
    }
    intact()
    desktop.client.minimized = []
    desktop.hiddenApps = [hidden.pid]
    #expect(throws: CompareRefusal.unavailable(hidden)) {
      try spaces.selectComparison(hidden, desktop: desktop)
    }
    intact()
    desktop.hiddenApps = []
    spaces.remove(sibling)
    #expect(throws: CompareRefusal.unavailable(sibling)) {
      try spaces.selectComparison(sibling, desktop: desktop)
    }
    intact()
    #expect(spaces.concealer.concealed[hidden] != nil)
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

  private func legacyMinimize() throws -> (SpaceSession, ScriptedDesktop) {
    var (spaces, desktop) = try fixture.start()
    let home = try #require(spaces.concealer.concealed[hidden]?.restore)
    let key = try #require(desktop.key(hidden))
    let record = RecoveryRecord(window: key, restore: home, minimized: true)
    desktop.client.frames[hidden] = home
    desktop.client.minimized = [hidden]
    _ = try spaces.concealer.adopt(record, screens: desktop.screens, client: desktop.client).get()
    return (spaces, desktop)
  }

  @Test(arguments: [true, false])
  func refusedLegacyRevealPreservesRecoveryAcrossRestart(crashBeforeReveal: Bool) throws {
    var (spaces, desktop) = try legacyMinimize()
    let frames = desktop.client.frames
    let original = try #require(spaces.concealer.concealed[hidden])
    try spaces.startComparison(focused: first, desktop: desktop)
    let store = desktop.store
    var beforeReveal: RecoveryState?
    desktop.client.beforeWrite = { id in
      if id == hidden { beforeReveal = try? store.load() }
    }
    #expect(throws: CompareRefusal.unavailable(hidden)) {
      try spaces.selectComparison(hidden, desktop: desktop)
    }
    desktop.client.beforeWrite = nil
    #expect(spaces.comparison.phase == .idle && spaces.pendingComparisonReturns.isEmpty)
    #expect(spaces.concealer.concealed[hidden] == original)
    #expect(desktop.client.frames == frames && desktop.client.minimized == [hidden])
    #expect(desktop.reserved.isEmpty)
    let snapshot = try #require(beforeReveal)
    let saved = try crashBeforeReveal ? snapshot : store.load()
    #expect(saved.hidden.first { $0.window.id == hidden }?.minimized == true)

    desktop.client.allowUnminimize = true
    let returned = spaces.endComparison(.interrupted, desktop: desktop)
    #expect(returned)
    var recovery = Recovery(saved)
    var fresh = Concealer()
    let unresolved = recovery.revealAll(
      live: { _ in true }, now: 0, concealer: &fresh, unminimizable: { _ in true },
      screens: desktop.screens, client: desktop.client)
    #expect(unresolved.isEmpty && desktop.client.minimized.isEmpty)
    #expect(desktop.client.frames[hidden] == original.restore)
  }

  @Test func retryAfterRefusalCanRevealButFailToPlaceThePartner() throws {
    var (spaces, desktop) = try legacyMinimize()
    let home = desktop.client.frames[hidden]
    try spaces.startComparison(focused: first, desktop: desktop)
    #expect(throws: CompareRefusal.unavailable(hidden)) {
      try spaces.selectComparison(hidden, desktop: desktop)
    }
    desktop.client.allowUnminimize = true
    desktop.client.writes[hidden] = 0
    try spaces.startComparison(focused: first, desktop: desktop)
    #expect(throws: CompareRefusal.unavailable(hidden)) {
      try spaces.selectComparison(hidden, desktop: desktop)
    }
    #expect(spaces.pendingComparisonReturns == [hidden] && desktop.client.minimized.isEmpty)
    let saved = try desktop.store.load()
    #expect(saved.hidden.first { $0.window.id == hidden }?.minimized == false)
    desktop.client.writes = [:]
    let returned = spaces.endComparison(.interrupted, desktop: desktop)
    #expect(returned && spaces.concealer.concealed[hidden]?.restore == home)
    #expect(desktop.client.frames[hidden] != home)
  }

  @Test func userMinimizeAfterLegacyRevealIsNotBallastsToUndo() throws {
    var (spaces, desktop) = try legacyMinimize()
    desktop.client.allowUnminimize = true
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(hidden, desktop: desktop)
    #expect(desktop.client.minimized.isEmpty)
    desktop.client.minimized.insert(hidden)
    var recovery = Recovery(try desktop.store.load())
    var fresh = Concealer()
    let unresolved = recovery.revealAll(
      live: { _ in true }, now: 0, concealer: &fresh, unminimizable: { _ in true },
      screens: desktop.screens, client: desktop.client)
    #expect(unresolved == [hidden] && desktop.client.minimized == [hidden])
    let ended = spaces.endComparison(.dismiss, desktop: desktop)
    #expect(!ended && spaces.pendingComparisonReturns == [hidden])
    desktop.client.minimized.remove(hidden)
    let retried = spaces.endComparison(.interrupted, desktop: desktop)
    #expect(retried && spaces.concealer.concealed[hidden]?.method != .minimized)
  }

  @Test(arguments: [-300, 300])
  func aClampedReadbackIsRefusedAndRolledBack(delta: CGFloat) throws {
    var (spaces, scripted) = try fixture.start()
    let frames = scripted.client.frames
    let desktop = TestDesktop(
      ClampClient(base: scripted.client, minWidth: 450), screens: scripted.screens)
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    #expect(throws: CompareRefusal.unavailable(delta < 0 ? first : remote)) {
      try spaces.resizeComparison(by: delta, desktop: desktop)
    }
    #expect(spaces.comparison.phase == .idle && desktop.reserved.last == .some(nil))
    #expect(scripted.client.frames == frames)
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
