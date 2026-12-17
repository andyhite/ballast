import BallastCore
import CoreGraphics
import Testing

@Suite struct CompareInterruptionTests {
  private let fixture = SpaceTransitionTests()
  private let first = WindowID(pid: 10, number: 1)
  private let remote = WindowID(pid: 30, number: 1)
  private let builtIn = DisplayDescriptor(
    id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800))

  private func exit(_ spaces: SpaceSession) -> CompareSession.Exit? {
    guard case .returning(let plan) = spaces.comparison.phase else { return nil }
    return plan.exit
  }

  /// Windows of a shown Space are on screen at home; every other window is hidden.
  private func settled(
    _ spaces: SpaceSession, _ desktop: ScriptedDesktop, home: [WindowID: CGRect]
  ) throws {
    for id in home.keys {
      if spaces.isShown(spaces.model.spaceID(containing: id)) {
        #expect(spaces.concealer.concealed[id] == nil)
        #expect(desktop.client.frames[id] == home[id])
      } else {
        #expect(spaces.concealer.concealed[id] != nil)
      }
    }
    let saved = try desktop.store.load()
    #expect(Set(saved.hidden.map(\.window.id)) == Set(spaces.concealer.concealed.keys))
  }

  enum Exclusion: CaseIterable { case minimize, hideApp, fullscreen }

  @Test(arguments: Exclusion.allCases, [false, true])
  func excludedPaneWaitsForVerifiedReturn(_ exclusion: Exclusion, onRight: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let home = desktop.client.frames
    let (pane, peer) = onRight ? (remote, first) : (first, remote)
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    desktop.comparisonFocus = peer
    let split = desktop.client.frames[pane]
    switch exclusion {
    case .minimize: desktop.client.minimized = [pane]
    case .hideApp:
      desktop.hiddenApps = [pane.pid]
      #expect(spaces.needsAppVisibilityCheck(pane))
    case .fullscreen: desktop.fullscreen = [pane]
    }
    spaces.checkComparisonPanes(pane, desktop: desktop)
    #expect(exit(spaces) == .interrupted && spaces.pendingComparisonReturns == [pane])
    #expect(desktop.reserved.last == .some(nil) && desktop.activated == [remote])
    #expect(desktop.client.frames[peer] == home[peer] && desktop.client.frames[pane] == split)
    let saved = try desktop.store.load()
    #expect(!saved.hidden.contains { $0.window.id == peer })
    #expect(saved.hidden.first { $0.window.id == pane }?.restore == home[pane])

    let blocked = spaces.endComparison(.interrupted, desktop: desktop)
    #expect(!blocked && desktop.client.frames[pane] == split)
    desktop.client.minimized = []
    desktop.hiddenApps = []
    desktop.fullscreen = []
    desktop.client.ignoresMoves = [pane]
    let ignored = spaces.endComparison(.interrupted, desktop: desktop)
    #expect(!ignored && spaces.pendingComparisonReturns == [pane])
    #expect(try desktop.store.load().hidden.contains { $0.window.id == pane })
    desktop.client.ignoresMoves = []
    spaces.endComparison(.interrupted, desktop: desktop)
    #expect(spaces.comparison.phase == .idle && desktop.activated == [remote])
    try settled(spaces, desktop, home: home)
  }

  @Test func failedReturnsBackOffIndependentlyUntilVerified() throws {
    var (spaces, desktop) = try fixture.start()
    let home = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    var times: [WindowID: [Int]] = [:]
    var now = 0
    desktop.client.beforeWrite = { [weak desktop] id in
      times[id, default: []].append(now)
      if times[id]?.count == (id == first ? 2 : 5) {
        desktop?.client.ignoresMoves.remove(id)
      }
    }
    desktop.client.ignoresMoves = [first, remote]
    for tick in stride(from: 0, through: 60, by: 2) {
      now = tick
      let ended = spaces.endComparison(.interrupted, desktop: desktop, pollAt: Double(tick))
      #expect(ended == (tick == 60))
      let saved = try desktop.store.load()
      for pane in [first, remote] {
        let pending = tick < (pane == first ? 4 : 60)
        #expect(spaces.isComparing(pane) == pending)
        let record = saved.hidden.first { $0.window.id == pane }
        #expect(record?.restore == (pending ? home[pane] : nil))
      }
    }
    #expect(times[first] == [0, 4])
    #expect(times[remote] == [0, 4, 12, 28, 60])
    #expect(spaces.comparison.phase == .idle && desktop.activated == [remote])
    try settled(spaces, desktop, home: home)
    try spaces.startComparison(focused: first, desktop: desktop)
  }

  @Test(arguments: [false, true])
  func excludedReturnsSkipWritesUntilTheFirstEligiblePoll(fullscreen: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let home = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    if fullscreen { desktop.fullscreen = [remote] } else { desktop.hiddenApps = [remote.pid] }
    var writes: [WindowID] = []
    desktop.client.beforeWrite = { writes.append($0) }
    for now in [0.0, 2, 4, 6] {
      spaces.endComparison(.interrupted, desktop: desktop, pollAt: now)
      #expect(writes == [first] && spaces.pendingComparisonReturns == [remote])
    }
    #expect(throws: CompareRefusal.returning(remote)) {
      try spaces.startComparison(focused: first, desktop: desktop)
    }
    desktop.fullscreen = []
    desktop.hiddenApps = []
    let ended = spaces.endComparison(.interrupted, desktop: desktop, pollAt: 8)
    #expect(ended && writes == [first, remote])
    try settled(spaces, desktop, home: home)
  }

  @Test func closeDuringBackoffReleasesOnlyTheClosedWindow() throws {
    var (spaces, desktop) = try fixture.start()
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    desktop.client.writes = [first: 0, remote: 0]
    spaces.endComparison(.dismiss, desktop: desktop, pollAt: 0)
    desktop.client.beforeWrite = { _ in Issue.record("Unexpected write during backoff") }
    spaces.remove(remote)
    spaces.endComparison(.interrupted, desktop: desktop, pollAt: 2)
    let saved = try desktop.store.load()
    #expect(!saved.hidden.contains { $0.window.id == remote })
    #expect(saved.hidden.contains { $0.window.id == first })
    spaces.remove(first)
    spaces.endComparison(.interrupted, desktop: desktop, pollAt: 2)
    #expect(spaces.comparison.phase == .idle)
    #expect(try !desktop.store.load().hidden.contains { $0.window.id == first })
  }

  @Test func sweepCatchesAMissedChangeWithoutTreatingFailedReadsAsMoves() throws {
    var (spaces, desktop) = try fixture.start()
    try spaces.startComparison(focused: first, desktop: desktop)
    let picker = spaces.comparison
    desktop.client.unreadable = [first]
    desktop.placement = { _ in .failure(.unresponsive) }
    spaces.checkComparisonPanes(first, desktop: desktop)
    #expect(spaces.comparison == picker)
    desktop.client.unreadable = []
    desktop.placement = nil
    desktop.fullscreen = [first]
    spaces.checkComparisonPanes(desktop: desktop)
    #expect(exit(spaces) == .interrupted && spaces.pendingComparisonReturns == [first])
  }

  enum Setting: CaseIterable { case innerGap, outerGap, barAutoHide, border }

  @Test(arguments: Setting.allCases)
  func workAreaChangesReleaseBothLayoutsBeforeRetiling(_ setting: Setting) throws {
    var (spaces, desktop) = try fixture.start()
    let bounds = desktop.screens[0].frame
    desktop.screens[0] = ScreenArea(
      id: 1, frame: bounds, visible: bounds, primaryHeight: bounds.height, bars: true)
    let home = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    var config = fixture.config
    switch setting {
    case .innerGap: config.innerGap += 1
    case .outerGap: config.outerGap += 1
    case .barAutoHide: config.barAutoHide.toggle()
    case .border: config.borderWidth += 1
    }
    let retile = spaces.prepareConfigurationRetile(
      geometryChanged: config.changesWorkArea(from: fixture.config), displaysChanged: false,
      desktop: desktop)
    if setting == .border {
      #expect(!retile && spaces.comparison.id != nil && spaces.reservesLayout(fixture.one))
      return
    }
    #expect(retile && spaces.comparison.phase == .idle)
    #expect(!spaces.reservesLayout(fixture.one) && !spaces.reservesLayout(fixture.three))
    #expect(desktop.reserved.last == .some(nil) && desktop.activated == [remote])
    try settled(spaces, desktop, home: home)

    let space = try #require(spaces.model.space(fixture.one))
    let screen = desktop.screens[0]
    func pass(_ settings: Configuration) -> LayoutPass {
      let input = LayoutInput(
        screen: screen, screens: desktop.screens, config: settings, windows: space.windows,
        floating: [], minimums: [:], frames: home)
      return LayoutPass(
        space: space, screen: screen.id, layout: .grid, state: SpaceLayoutState(), input: input)
    }
    let updated = pass(config)
    _ = try spaces.place(updated, desktop: desktop) { _ in }.get()
    #expect(spaces.placedFrames[fixture.one] == updated.placed)
    #expect(updated.placed != pass(fixture.config).placed)
  }

  @Test(arguments: [false, true])
  func displayLossReturnsEverySideToTheNewSetup(active: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let home = desktop.client.frames
    let (states, placed, order) = (
      spaces.layoutStates, spaces.placedFrames, spaces.model.spaces.map(\.windows)
    )
    try spaces.startComparison(focused: first, desktop: desktop)
    if active { try spaces.selectComparison(remote, desktop: desktop) }
    let activated = desktop.activated
    let moved = desktop.client.moved

    spaces.interruptComparison(desktop: desktop)
    #expect(exit(spaces) == .interrupted && spaces.comparison.id == nil)
    #expect(!spaces.reservesLayout(fixture.one) && !spaces.reservesLayout(fixture.three))
    #expect(active ? desktop.reserved.last == .some(nil) : desktop.reserved.isEmpty)
    #expect(desktop.client.moved == moved)

    spaces.setup.displaysChanged([builtIn], model: spaces.model, saved: fixture.config.mappings)
    desktop.screens = [desktop.screens[0]]
    let ended = spaces.endComparison(.interrupted, desktop: desktop)
    #expect(ended && spaces.comparison.phase == .idle && spaces.pendingComparisonReturns.isEmpty)
    _ = try spaces.showShown(desktop: desktop).get()
    #expect(Set(spaces.setup.visible.keys) == [.builtIn])
    try settled(spaces, desktop, home: home)
    #expect(desktop.activated == activated)
    #expect(spaces.layoutStates == states && spaces.placedFrames == placed)
    #expect(spaces.model.spaces.map(\.windows) == order)
  }

  @Test(arguments: [false, true])
  func sleepOrAccessLossKeepsBothReturnsUntilRecovery(accessLost: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let home = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    let writes = desktop.client.moved
    spaces.interruptComparison(desktop: desktop)
    let saved = try desktop.store.load()
    for pane in [first, remote] {
      #expect(saved.hidden.first { $0.window.id == pane }?.restore == home[pane])
    }
    #expect(desktop.client.moved == writes)
    if accessLost {
      var recovery = Recovery(saved)
      var fresh = Concealer()
      desktop.client.unreadable = [first, remote]
      _ = recovery.retry(
        live: { _ in true }, now: 0, concealer: &fresh, screens: desktop.screens,
        client: desktop.client)
      #expect(Set(recovery.leftover.hidden.map(\.window.id)) == [first, remote])
      desktop.client.unreadable = []
      _ = recovery.retry(
        live: { _ in true }, now: 10, concealer: &fresh, screens: desktop.screens,
        client: desktop.client)
      #expect(recovery.leftover.hidden.isEmpty)
    } else {
      spaces.interruptComparison(desktop: desktop)
      #expect(desktop.client.moved == writes)
      spaces.endComparison(.interrupted, desktop: desktop)
      try settled(spaces, desktop, home: home)
    }
    #expect(desktop.client.frames == home && desktop.activated == [remote])
  }

  @Test func deniedReturnRetriesAfterNavigationWithCurrentVisibility() throws {
    var (spaces, desktop) = try fixture.start()
    let home = desktop.client.frames
    let revealed = try #require(spaces.model.space(fixture.two)?.windows.first)
    let target = spaces.concealer.concealed[revealed]?.restore
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    spaces.interruptComparison(desktop: desktop)
    desktop.client.writes[first] = 0
    let denied = spaces.endComparison(.interrupted, desktop: desktop)
    #expect(!denied)
    #expect(spaces.pendingComparisonReturns == [first])
    #expect(desktop.client.frames[remote] == home[remote])

    // The user moves to Space two while the return is still owed.
    let shown = spaces.show(fixture.two, raise: false, desktop: desktop)
    #expect((try? shown.get()) != nil)
    desktop.client.writes = [:]
    let retried = spaces.endComparison(.interrupted, desktop: desktop)
    #expect(retried)
    _ = try spaces.showShown(desktop: desktop).get()
    #expect(spaces.comparison.phase == .idle && spaces.pendingComparisonReturns.isEmpty)
    #expect(spaces.concealer.concealed[first]?.restore == home[first])
    #expect(desktop.client.frames[first] != home[first])
    #expect(desktop.client.frames[revealed] == target)
    #expect(desktop.activated == [remote])
  }

  @Test func stoppingReturnsAnInvisiblePartnerDirectlyInsteadOfParkingItAgain() throws {
    var (spaces, desktop) = try fixture.start()
    let hidden = try #require(spaces.model.space(fixture.two)?.windows.first)
    let home = try #require(spaces.concealer.concealed[hidden]?.restore)
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(hidden, desktop: desktop)
    let ended = spaces.endComparison(.interrupted, desktop: desktop, revealingAll: true)
    #expect(ended && desktop.client.frames[hidden] == home)
    #expect(spaces.concealer.concealed[hidden] == nil)
    #expect(try !desktop.store.load().hidden.contains { $0.window.id == hidden })
  }

  enum Path: CaseIterable { case pause, quit, update, retry }

  @Test(arguments: Path.allCases, [false, true])
  func ownedReturnSurvivesPauseQuitUpdateAndRetry(path: Path, unplug: Bool) throws {
    var (spaces, desktop) = try fixture.start()
    let owed = unplug ? remote : first
    if unplug {
      // Only one point of the original frame will remain on the built-in display.
      desktop.client.frames[remote] = CGRect(x: 999, y: 100, width: 400, height: 400)
    }
    let home = desktop.client.frames
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    spaces.interruptComparison(desktop: desktop)
    if unplug {
      desktop.screens = [desktop.screens[0]]
      spaces.setup.displaysChanged([builtIn], model: spaces.model, saved: fixture.config.mappings)
    }
    desktop.client.writes[owed] = 0
    let denied = spaces.endComparison(.interrupted, desktop: desktop, revealingAll: true)
    #expect(!denied)
    let saved = try desktop.store.load()
    #expect(saved.hidden.contains { $0.window.id == owed && $0.restore == home[owed] })
    #expect(!saved.hidden.contains { $0.window.id == (unplug ? first : remote) })

    var recovery = Recovery(saved)
    var concealer = Concealer()
    func run() -> [WindowID] {
      switch path {
      case .pause:
        return recovery.revealForPause(
          live: { _ in true }, concealer: &concealer, appHidden: { _ in false },
          screens: desktop.screens, client: desktop.client)
      case .quit:
        return recovery.revealAll(
          live: { _ in true }, now: 0, concealer: &concealer, unminimizable: { _ in true },
          screens: desktop.screens, client: desktop.client)
      case .update:
        return recovery.revealForUpdate(
          live: { _ in true }, now: 0, concealer: &concealer, unminimizable: { _ in true },
          screens: desktop.screens, client: desktop.client)
      case .retry:
        _ = recovery.retry(
          live: { _ in true }, now: 0, force: true, concealer: &concealer,
          screens: desktop.screens, client: desktop.client)
        return recovery.leftover.hidden.map(\.window.id)
      }
    }
    #expect(run() == [owed])
    #expect(desktop.client.frames[owed] != home[owed])
    desktop.client.writes = [:]
    #expect(run().isEmpty && recovery.leftover.hidden.isEmpty)
    let frame = try #require(desktop.client.frames[owed])
    #expect(Concealer.isReachable(frame, on: desktop.screens))
    if !unplug { #expect(frame == home[owed]) }
    #expect(desktop.activated == [remote])
  }

  @Test func unpluggedPartnerMustReachTheRemainingDisplayBeforeRelease() throws {
    var (spaces, desktop) = try fixture.start()
    let home = CGRect(x: 999, y: 100, width: 400, height: 400)
    desktop.client.frames[remote] = home
    try spaces.startComparison(focused: first, desktop: desktop)
    try spaces.selectComparison(remote, desktop: desktop)
    spaces.interruptComparison(desktop: desktop)
    desktop.screens = [desktop.screens[0]]
    spaces.setup.displaysChanged([builtIn], model: spaces.model, saved: fixture.config.mappings)
    desktop.client.redirectNext[remote] = home
    let denied = spaces.endComparison(.interrupted, desktop: desktop, revealingAll: true)
    #expect(!denied && spaces.pendingComparisonReturns == [remote])
    let saved = try desktop.store.load()
    #expect(saved.hidden.contains { $0.window.id == remote })

    let returned = spaces.endComparison(.interrupted, desktop: desktop, revealingAll: true)
    let frame = try #require(desktop.client.frames[remote])
    #expect(returned && Concealer.isReachable(frame, on: desktop.screens))
    #expect(try !desktop.store.load().hidden.contains { $0.window.id == remote })
  }
}
