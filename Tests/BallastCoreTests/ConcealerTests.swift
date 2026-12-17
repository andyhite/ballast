import BallastCore
import CoreGraphics
import Foundation
import Testing

private let notes1 = WindowID(pid: 20, number: 201)
private let notes2 = WindowID(pid: 20, number: 202)
private let terminal = WindowID(pid: 30, number: 301)
private let clamper = WindowID(pid: 40, number: 401)

/// A screen given directly in Accessibility coordinates (y down from the primary's top).
private func screen(_ id: UInt32, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat)
  -> ScreenArea
{
  let cocoa = CGRect(x: x, y: -y - h, width: w, height: h)
  return ScreenArea(id: id, frame: cocoa, visible: cocoa, primaryHeight: 0)
}

private let laptop = screen(1, 0, 0, 1512, 982)
/// Side by side: an external right of the laptop, tops aligned.
private let right = screen(2, 1512, 0, 2560, 1440)
/// Stacked: an external below the laptop.
private let below = screen(3, 0, 982, 1920, 1080)
/// Left of the primary: negative coordinates.
private let left = screen(4, -2560, -200, 2560, 1440)

/// A window server stand-in. Apps can constrain the whole window or just its title bar.
private final class FakeClient: ConcealClient {
  var frames: [WindowID: CGRect]
  var minimized: Set<WindowID> = []
  var clamping: Set<Int32> = []
  var bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
  var keepTitleBar = false
  var roundToCells = false
  var unresponsive: Set<Int32> = []
  var rejectedState: WindowID?
  var rejectedFrame: WindowID?
  /// Every window whose state was asked for: each takeover try starts with one.
  var stateReads: [WindowID] = []
  var frameWrites: [WindowID] = []
  var resizeCount = 0
  enum Op: Hashable { case read, write }
  /// Per-operation behavior: which of a window's frame reads or writes (counted from 0) time
  /// out. A failed write is not applied.
  var failAt: [WindowID: [Op: Set<Int>]] = [:]
  private var calls: [WindowID: [Op: Int]] = [:]

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  private func fails(_ op: Op, _ window: WindowID) -> Bool {
    let n = calls[window, default: [:]][op, default: 0]
    calls[window, default: [:]][op] = n + 1
    return unresponsive.contains(window.pid) || failAt[window]?[op]?.contains(n) == true
  }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    if fails(.read, window) { return .failure(.unresponsive) }
    guard window != rejectedFrame, let frame = frames[window] else { return .failure(.rejected) }
    return .success(frame)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    if fails(.write, window) { return .failure(.unresponsive) }
    var frame = target
    if target.size != current.size { resizeCount += 1 }
    if roundToCells {
      frame.size.width = (target.width / 8).rounded() * 8
      frame.size.height = (target.height / 8).rounded() * 8
    }
    if clamping.contains(window.pid) {
      frame.origin.x = min(max(frame.minX, bounds.minX), bounds.maxX - frame.width)
      frame.origin.y = min(max(frame.minY, bounds.minY), bounds.maxY - frame.height)
    } else if keepTitleBar {
      frame.origin.x = min(max(frame.minX, bounds.minX - frame.width + 1), bounds.maxX - 1)
      frame.origin.y = min(frame.minY, bounds.maxY - 24)
    }
    frames[window] = frame
    frameWrites.append(window)
    return .success(())
  }

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    stateReads.append(window)
    if unresponsive.contains(window.pid) { return .failure(.unresponsive) }
    if window == rejectedState { return .failure(.rejected) }
    return .success(minimized.contains(window))
  }
}

private func ok(_ result: Result<Void, ConcealError>) -> Bool {
  if case .success = result { true } else { false }
}

private func failure(_ result: Result<Void, ConcealError>) -> ConcealError? {
  if case .failure(let error) = result { error } else { nil }
}

private func hidden(_ frame: CGRect, _ screens: [ScreenArea]) -> Bool {
  Concealer.exposure(frame, on: screens) <= Concealer.maxExposure
}

@Suite struct ConcealerTests {
  let window = CGRect(x: 100, y: 100, width: 800, height: 600)

  @Test(arguments: [true, false])
  func heldQuitRestoresOnlyWithAccessAndKeepsUnverifiedRecords(access: Bool) throws {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var state = crashedSession([notes1, notes2, terminal], screens: [laptop], client: client)
    let original = state
    let parked = client.frames
    client.stateReads = []
    client.unresponsive = [notes1.pid]
    let gated = GatedClient(client, gate: OwnerGate(clock: { 0 }))
    switch QuitRestoration(access: access, observing: false, paused: false) {
    case .immediate: break
    case .recorded:
      let back = state.restoreHidden(screens: [laptop], started: { _ in 1000 }, client: gated)
      #expect(back == [key(terminal)])
    case .paused, .active: Issue.record("A held session has no live windows to manage")
    }
    if access {
      #expect(client.frames[terminal] == window)
      #expect(client.stateReads.filter { $0.pid == notes1.pid }.count == 1)
      #expect(state.hidden == original.hidden.filter { $0.window.id != terminal })
      #expect(state.spaces == original.spaces)
    } else {
      #expect(state == original && client.frames == parked)
      #expect(client.stateReads.isEmpty)
    }
  }

  @Test func laptopPrefersCompletelyOffscreen() {
    let spot = Concealer.parkingSpots(for: window, on: [laptop]).first
    #expect(spot == CGRect(x: 1512, y: 981, width: 800, height: 600))
    #expect(Concealer.exposure(spot!, on: [laptop]) == 0)
  }

  @Test func sideBySideSkipsCornersTheNeighborCovers() {
    let screens = [laptop, right]
    let spots = Concealer.parkingSpots(for: window, on: screens)
    // The laptop's right edge is covered, so park beyond the left edge.
    #expect(spots.first == CGRect(x: -800, y: 981, width: 800, height: 600))
    #expect(spots.allSatisfy { hidden($0, screens) })
    #expect(!spots.contains(CGRect(x: 1511, y: 981, width: 800, height: 600)))
  }

  @Test func stackedSkipsCornersTheScreenBelowCovers() {
    let screens = [laptop, below]
    let spots = Concealer.parkingSpots(for: window, on: screens)
    #expect(!spots.contains { $0.minY < below.frame.minY && !$0.intersection(below.frame).isEmpty })
    #expect(spots.allSatisfy { hidden($0, screens) })
    #expect(!spots.isEmpty)
  }

  @Test func diagonalNeighborCoversTheCornerItTouches() {
    let diagonal = screen(5, 1512, 982, 1920, 1080)
    let spots = Concealer.parkingSpots(for: window, on: [laptop, diagonal])
    #expect(!spots.contains(CGRect(x: 1511, y: 981, width: 800, height: 600)))
  }

  @Test func negativeCoordinatesParkOnTheirOwnScreen() {
    let onLeft = CGRect(x: -2000, y: 0, width: 800, height: 600)
    let screens = [laptop, left]
    let spot = Concealer.parkingSpots(for: onLeft, on: screens).first!
    // Home first: the left screen's bottom-right corner reaches below the laptop, not onto it.
    #expect(spot == CGRect(x: 0, y: 1239, width: 800, height: 600))
    #expect(hidden(spot, screens))
  }

  @Test func concealThenRevealRestoresTheExactFrame() {
    let client = FakeClient([notes1: window])
    var concealer = Concealer()
    #expect(concealer.conceal(notes1, screens: [laptop], client: client) == .success(true))
    #expect(hidden(client.frames[notes1]!, [laptop]))
    #expect(ok(concealer.reveal(notes1, screens: [laptop], client: client)))
    #expect(client.frames[notes1] == window)
    #expect(concealer.concealed.isEmpty)
  }

  @Test func titleBarClampedAboveDockStaysParkedUntilSwitchBack() throws {
    let bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 80, width: 1512, height: 878)
    let screen = ScreenArea(id: 1, frame: bounds, visible: visible, primaryHeight: 982)
    let client = FakeClient([notes1: window])
    client.bounds = screen.visible
    client.keepTitleBar = true
    var concealer = Concealer()
    #expect(try concealer.conceal(notes1, screens: [screen, right], client: client).get())
    let parked = try #require(client.frames[notes1])
    #expect(parked.intersection(screen.visible).size == CGSize(width: 1, height: 24))
    #expect(parked.intersection(right.frame).isEmpty)
    client.frameWrites = []
    try concealer.repark(notes1, screens: [screen, right], client: client).get()
    #expect(client.frameWrites.isEmpty)
    try concealer.reveal(notes1, screens: [screen, right], client: client).get()
    #expect(client.frames[notes1] == window)
    #expect(client.minimized.isEmpty)
  }

  @Test func twoWindowsOfOneAppSwitchIndependently() {
    let other = CGRect(x: 300, y: 200, width: 500, height: 400)
    let client = FakeClient([notes1: window, notes2: other])
    var concealer = Concealer()
    // Space 2 (notes2) is hidden; switching to it hides Space 1 (notes1).
    _ = concealer.conceal(notes2, screens: [laptop], client: client)
    let report = concealer.switchSpaces(
      conceal: [notes1], reveal: [notes2], screens: [laptop], client: client)
    #expect(report.failure == nil)
    #expect(report.concealed == [notes1] && report.revealed == [notes2])
    #expect(hidden(client.frames[notes1]!, [laptop]))
    #expect(client.frames[notes2] == other)
    // And back again, repeatedly.
    for _ in 0..<3 {
      _ = concealer.switchSpaces(
        conceal: [notes2], reveal: [notes1], screens: [laptop], client: client)
      _ = concealer.switchSpaces(
        conceal: [notes1], reveal: [notes2], screens: [laptop], client: client)
    }
    #expect(client.frames[notes2] == other)
    #expect(concealer.concealed[notes1]?.restore == window)
  }

  @Test func userMinimizedWindowIsNeitherConcealedNorRestored() {
    let client = FakeClient([notes1: window, terminal: window])
    client.minimized = [notes1]
    var concealer = Concealer()
    let away = concealer.switchSpaces(
      conceal: [notes1, terminal], reveal: [], screens: [laptop], client: client)
    #expect(away.concealed == [terminal])
    let back = concealer.switchSpaces(
      conceal: [], reveal: [notes1, terminal], screens: [laptop], client: client)
    #expect(back.revealed == [terminal])
    #expect(client.minimized == [notes1])
    #expect(!client.frameWrites.contains(notes1))
  }

  @Test func concealFailureRollsBackAndNamesTheWindow() {
    let client = FakeClient([terminal: window, clamper: window, notes2: window])
    client.clamping = [clamper.pid]
    let before = client.minimized
    var concealer = Concealer()
    _ = concealer.conceal(notes2, screens: [laptop], client: client)
    let report = concealer.switchSpaces(
      conceal: [terminal, clamper], reveal: [notes2], screens: [laptop], client: client)
    #expect(report.failure?.window == clamper)
    #expect(report.failure?.step == .conceal)
    #expect(report.failure?.error == .noSafeSpot)
    #expect(report.failure?.stranded == [])
    #expect(report.concealed.isEmpty && report.revealed.isEmpty)
    // Prior state: the outgoing Space is back where it was, the incoming one still hidden.
    #expect(client.frames[terminal] == window)
    #expect(client.frames[clamper] == window)
    #expect(client.minimized == before)
    #expect(hidden(client.frames[notes2]!, [laptop]))
    #expect(Set(concealer.concealed.keys) == [notes2])
  }

  @Test func revealFailureRollsBackTheWholeSwitch() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var concealer = Concealer()
    _ = concealer.conceal(notes2, screens: [laptop], client: client)
    _ = concealer.conceal(terminal, screens: [laptop], client: client)
    client.unresponsive = [terminal.pid]
    let report = concealer.switchSpaces(
      conceal: [notes1], reveal: [notes2, terminal], screens: [laptop], client: client)
    #expect(report.failure?.window == terminal)
    #expect(report.failure?.error == .frame(.unresponsive))
    #expect(report.failure?.stranded == [])
    #expect(client.frames[notes1] == window)
    #expect(hidden(client.frames[notes2]!, [laptop]))
    #expect(Set(concealer.concealed.keys) == [notes2, terminal])
  }

  @Test func interruptedMoveKeepsItsGoalAndRevealsDirectlyAtTheFinalTile() {
    let shifted = window.offsetBy(dx: -40, dy: 0)
    let start = window.offsetBy(dx: 40, dy: 0)
    let client = FakeClient([notes1: shifted, notes2: window])
    var concealer = Concealer()
    _ = concealer.conceal(notes2, screens: [laptop], client: client)
    let report = concealer.switchSpaces(
      conceal: [notes1], reveal: [notes2], screens: [laptop], client: client,
      restoreFrames: [notes1: window], targets: [notes2: start])
    #expect(report.failure == nil)
    #expect(client.frames[notes2] == start)
    let parking = concealer.noteParkedMove(notes1, frame: client.frames[notes1]!, screens: [laptop])
    let reveal = concealer.noteParkedMove(notes2, frame: start, screens: [laptop])
    #expect(!parking && !reveal)
    #expect(concealer.concealed[notes1]?.restore == window)
    #expect(concealer.concealed[notes2] == nil)
  }

  @Test func switchingAtASharedEdgeNeverAsksTheAppToResize() {
    let edge = CGRect(x: 1512, y: 40, width: 1200, height: 880)
    let client = FakeClient([notes1: edge, notes2: edge])
    var concealer = Concealer()
    for (outgoing, incoming) in [(notes1, notes2), (notes2, notes1)] {
      _ = concealer.conceal(incoming, screens: [laptop, right], client: client)
      let report = concealer.switchSpaces(
        conceal: [outgoing], reveal: [incoming], screens: [laptop, right], client: client)
      #expect(report.failure == nil)
      #expect(client.frames[incoming] == edge)
      #expect(client.frames[outgoing]?.size == edge.size)
      #expect(client.resizeCount == 0)
    }
  }

  @Test func slideRevealFailureRestoresOriginalRecordOfArrivals() {
    let shifted = window.offsetBy(dx: -40, dy: 0)
    let client = FakeClient([notes1: shifted, notes2: window, terminal: window])
    var concealer = Concealer()
    _ = concealer.conceal(notes2, screens: [laptop], client: client)
    _ = concealer.conceal(terminal, screens: [laptop], client: client)
    client.unresponsive = [terminal.pid]
    let report = concealer.switchSpaces(
      conceal: [notes1], reveal: [notes2, terminal], screens: [laptop], client: client,
      restoreFrames: [notes1: window], targets: [notes2: window.offsetBy(dx: 40, dy: 0)])
    #expect(report.failure?.window == terminal)
    #expect(client.frames[notes1] == window)
    #expect(concealer.concealed[notes2]?.restore == window)
    #expect(hidden(client.frames[notes2]!, [laptop]))
  }

  @Test func revealAfterItsDisplayIsGoneLandsOnARemainingScreen() {
    let onRight = CGRect(x: 2000, y: 100, width: 800, height: 600)
    let client = FakeClient([notes1: onRight])
    var concealer = Concealer()
    _ = concealer.conceal(notes1, screens: [laptop, right], client: client)
    #expect(ok(concealer.reveal(notes1, screens: [laptop], client: client)))
    #expect(Concealer.isReachable(client.frames[notes1]!, on: [laptop]))
  }

  @Test(arguments: PauseRevealTests.Stop.allCases)
  func roundedRestoreAfterUndockingClearsTheTimeout(stop: PauseRevealTests.Stop) throws {
    let original = CGRect(x: 1600, y: 100, width: 2000, height: 1200)
    let client = FakeClient([terminal: original])
    client.roundToCells = true
    var session = SpaceSession(model: SpaceModel(names: ["One"]))
    let docked = [laptop, right]
    try #require(try session.concealer.conceal(terminal, screens: docked, client: client).get())
    client.failAt[terminal] = [.write: [1]]
    #expect(
      failure(session.concealer.reveal(terminal, screens: docked, client: client))
        == .frame(.unresponsive))
    try #require(session.concealer.uncertain == [terminal])

    var motion = FrameApplier()
    let desktop = TestDesktop(client, screens: [laptop])
    let kept = try stop.restore(&session, motion: &motion, desktop: desktop)
    #expect(kept.isEmpty && session.concealer.concealed.isEmpty)
    #expect(client.frames[terminal] == CGRect(x: 0, y: 0, width: 1512, height: 984))
  }

  @Test func uncertainRestoreAcceptsAnOriginChangeOnlyOnItsDisplay() throws {
    let screens = [laptop, right]
    let client = FakeClient([terminal: window])
    var concealer = Concealer()
    try #require(try concealer.conceal(terminal, screens: screens, client: client).get())
    client.failAt[terminal] = [.write: [1]]
    _ = concealer.reveal(terminal, screens: screens, client: client)
    client.clamping = [terminal.pid]
    for dx: CGFloat in [1600, -600] {
      client.bounds = window.offsetBy(dx: dx, dy: 0)
      #expect(
        failure(concealer.reveal(terminal, screens: screens, client: client))
          == .notRestored(client.bounds))
      #expect(concealer.concealed[terminal]?.restore == window)
    }
    client.bounds = window.offsetBy(dx: 25, dy: 10)
    try concealer.reveal(terminal, screens: screens, client: client).get()
    #expect(client.frames[terminal] == client.bounds && concealer.concealed.isEmpty)
  }

  @Test func missingScreensCannotVerifyOrDiscardAHide() throws {
    let client = FakeClient([notes1: window])
    var concealer = Concealer()
    #expect(concealer.conceal(notes1, screens: [], client: client) == .failure(.noSafeSpot))
    #expect(concealer.concealed.isEmpty && client.frameWrites.isEmpty)
    try #require(try concealer.conceal(notes1, screens: [laptop], client: client).get())
    let record = RecoveryRecord(window: key(notes1), restore: window, parked: client.frames[notes1])
    client.frames[notes1] = window
    client.frameWrites = []
    var adopted = Concealer()
    #expect(try adopted.adopt(record, screens: [], client: client).get())
    #expect(adopted.uncertain == [notes1] && adopted.concealed[notes1]?.restore == window)
    #expect(concealer.conceal(notes1, screens: [], client: client) == .failure(.noSafeSpot))
    #expect(concealer.uncertain == [notes1])
    #expect(failure(concealer.repark(notes1, screens: [], client: client)) == .noSafeSpot)
    #expect(concealer.conceal(notes1, screens: [], client: client) == .failure(.noSafeSpot))
    #expect(concealer.uncertain == [notes1] && concealer.concealed[notes1]?.restore == window)
    #expect(client.frameWrites.isEmpty)
    try concealer.repark(notes1, screens: [laptop], client: client).get()
    #expect(hidden(client.frames[notes1]!, [laptop]))
  }

  @Test func unrevealableWindowKeepsItsRecord() {
    let client = FakeClient([notes1: window])
    var concealer = Concealer()
    _ = concealer.conceal(notes1, screens: [laptop], client: client)
    client.unresponsive = [notes1.pid]
    #expect(
      failure(concealer.reveal(notes1, screens: [laptop], client: client)) == .frame(.unresponsive))
    #expect(concealer.concealed[notes1]?.method == .unverified)
    #expect(concealer.concealed[notes1]?.restore == window)
  }

  @Test func aPartlyVisibleRevealIsNotProofOfParking() throws {
    let client = FakeClient([notes1: window])
    var concealer = Concealer()
    #expect(try concealer.conceal(notes1, screens: [laptop], client: client).get())
    let partial = window.offsetBy(dx: 1200, dy: 0)
    client.clamping = [notes1.pid]
    client.bounds = partial
    #expect(
      failure(concealer.reveal(notes1, screens: [laptop], client: client))
        == .notRestored(partial))
    #expect(concealer.uncertain == [notes1])
    client.clamping = []
    #expect(try concealer.conceal(notes1, screens: [laptop], client: client).get())
    #expect(hidden(client.frames[notes1]!, [laptop]))
    try concealer.reveal(notes1, screens: [laptop], client: client).get()
    #expect(client.frames[notes1] == window)
  }

  @Test func hideThatMovedButCannotBeVerifiedStaysRecordedAndReported() throws {
    let goal = window.offsetBy(dx: -40, dy: 0)  // where an interrupted slide was taking it
    let client = FakeClient([terminal: window, notes1: window, notes2: window])
    var concealer = Concealer()
    _ = concealer.conceal(notes2, screens: [laptop], client: client)
    // notes1 accepts the off-screen spot, then times out on verification and the rollback read.
    client.failAt[notes1] = [.read: [1, 2]]
    let report = concealer.switchSpaces(
      conceal: [terminal, notes1], reveal: [notes2], screens: [laptop], client: client,
      restoreFrames: [notes1: goal])
    #expect(report.failure?.window == notes1)
    #expect(report.failure?.error == .frame(.unresponsive))
    #expect(report.failure?.stranded == [notes1])
    #expect(hidden(client.frames[notes1]!, [laptop]))
    #expect(concealer.concealed[notes1]?.method == .unverified)
    #expect(concealer.concealed[notes1]?.restore == goal)
    // The rest of the switch is undone.
    #expect(client.frames[terminal] == window && concealer.concealed[terminal] == nil)
    #expect(hidden(client.frames[notes2]!, [laptop]))

    // The user minimizes it meanwhile: not claimed, and the record stays.
    client.minimized = [notes1]
    #expect(try !concealer.conceal(notes1, screens: [laptop], client: client).get())
    #expect(concealer.concealed[notes1]?.method == .unverified)
    client.minimized = []

    // A later hide parks it but keeps the original restore frame, never the off-screen one.
    #expect(try concealer.conceal(notes1, screens: [laptop], client: client).get())
    #expect(concealer.concealed[notes1]?.restore == goal)
    try concealer.reveal(notes1, screens: [laptop], client: client).get()
    #expect(client.frames[notes1] == goal)
    #expect(concealer.concealed.keys.sorted { $0.number < $1.number } == [notes2])
  }

  @Test func rejectedRollbackLeavesTheWindowUnresolved() {
    let client = FakeClient([notes1: window])
    // Moves, the readback times out, then the app refuses to be put back.
    client.failAt[notes1] = [.read: [1], .write: [1]]
    var concealer = Concealer()
    let report = concealer.switchSpaces(
      conceal: [notes1], reveal: [], screens: [laptop], client: client)
    #expect(report.failure?.window == notes1)
    #expect(report.failure?.stranded == [notes1])
    #expect(report.concealed.isEmpty)
    #expect(hidden(client.frames[notes1]!, [laptop]))
    #expect(concealer.concealed[notes1]?.method == .unverified)
    #expect(concealer.concealed[notes1]?.restore == window)
  }

  @Test func verifiedRollbackLeavesNoHiddenRecord() {
    let client = FakeClient([notes1: window])
    client.failAt[notes1] = [.read: [1]]
    var concealer = Concealer()
    let report = concealer.switchSpaces(
      conceal: [notes1], reveal: [], screens: [laptop], client: client)
    #expect(report.failure?.error == .frame(.unresponsive))
    #expect(report.failure?.stranded == [])
    #expect(client.frames[notes1] == window)
    #expect(concealer.concealed.isEmpty)
  }
}

private func key(_ id: WindowID, started: Double = 1000) -> WindowKey {
  WindowKey(pid: id.pid, started: started, number: id.number)
}

/// Hides `windows` on `screens` and returns what a crash would leave on disk.
private func crashedSession(_ windows: [WindowID], screens: [ScreenArea], client: FakeClient)
  -> RecoveryState
{
  var model = SpaceModel(names: ["One", "Two"])
  for id in windows { model.adopt(id, into: model.spaceOrder[1]) }
  var concealer = Concealer()
  for id in windows { _ = concealer.conceal(id, screens: screens, client: client) }
  return RecoveryState(
    model: model, shown: model.spaceOrder[0], concealer: concealer, key: { key($0) })
}

@Suite struct RecoveryTests {
  let window = CGRect(x: 100, y: 100, width: 800, height: 600)

  @Test func savedStateComesBackWithSpaceOrderBeforeNewWindows() throws {
    var model = SpaceModel(names: ["One", "Two"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    for id in [terminal, notes1, notes2] { model.adopt(id) }
    model.move(notes1, to: two)
    model.move(notes2, to: two, at: 0)
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var concealer = Concealer()
    _ = concealer.conceal(notes1, screens: [laptop], client: client)
    // notes2 is about to be hidden: its record exists before anything moves.
    let state = RecoveryState(
      model: model, shown: one, concealer: concealer, pending: [notes2: window],
      key: { key($0) })
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    #expect(try store.load() == RecoveryState())
    try store.save(state)
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url))
    let records = try #require((json as? [String: Any])?["hidden"] as? [[String: Any]])
    #expect(records.map { $0["minimized"] as? Bool } == [false, false])
    let loaded = try store.load()
    #expect(loaded == state)
    #expect(
      loaded.hidden == [
        RecoveryRecord(window: key(notes1), restore: window, parked: client.frames[notes1]),
        RecoveryRecord(window: key(notes2), restore: window),
      ])

    // Relaunch: a new window shows up first, then the survivors in another order.
    var recovery = Recovery(loaded)
    var relaunched = SpaceModel(names: ["One", "Two"])
    relaunched.focusSpace(two)
    if let shown = recovery.shown { relaunched.focusSpace(shown) }
    #expect(relaunched.focusedSpace == one)
    let newcomer = WindowID(pid: 50, number: 501)
    relaunched.adopt(newcomer, into: two)
    for id in [notes1, terminal, notes2] {
      #expect(recovery.place(id, key: key(id), in: &relaunched))
    }
    #expect(relaunched.space(two)?.windows == [notes2, notes1, newcomer])
    #expect(relaunched.space(one)?.windows == [terminal])
    #expect(recovery.leftover.spaces.allSatisfy { $0.windows.isEmpty })
    #expect(recovery.leftover.hidden == loaded.hidden)
  }

  /// Space Two held A, B (floating) and C, all hidden, when Ballast crashed. Restarts where the
  /// first or the middle window answers late, each saved and interrupted again, plus a new
  /// window and a user's reorder, never lose where the others belong.
  @Test func unmatchedWindowsKeepTheirSlotThroughSavesAndRepeatedRestarts() throws {
    let (a, b, c) = (notes1, notes2, terminal)
    let newcomer = WindowID(pid: 50, number: 501)
    let homes = Dictionary(
      uniqueKeysWithValues: [a, b, c].enumerated().map { i, id in
        (id, CGRect(x: 100 + CGFloat(i) * 50, y: 100, width: 800, height: 600))
      })
    let client = FakeClient(homes)
    var model = SpaceModel(names: ["One", "Two"])
    let two = model.spaceOrder[1]
    for id in [a, b, c] { model.adopt(id, into: two, floating: id == b) }
    var concealer = Concealer()
    for id in [a, b, c] { _ = concealer.conceal(id, screens: [laptop], client: client) }
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try store.save(
      RecoveryState(model: model, shown: model.spaceOrder[0], concealer: concealer) { key($0) })
    let restores = try store.load().hidden.map(\.restore)

    /// A restart where `arrivals` are listed in that order (the new window by its rule, onto
    /// Two), then `adjust` runs and the session is saved twice, as publishing does.
    func restart(_ arrivals: [WindowID], adjust: (inout SpaceModel) -> Void = { _ in })
      throws -> (SpaceModel, RecoveryState)
    {
      var recovery = Recovery(try store.load())
      var model = SpaceModel(names: ["One", "Two"])
      for id in arrivals {
        let rule = Adoption.place(space: two, floating: false)
        let back = recovery.adopt(id, key: key(id), as: rule, in: &model)
        #expect(back)
      }
      adjust(&model)
      for _ in 0..<2 {
        try store.save(
          RecoveryState(
            model: model, shown: model.spaceOrder[0], concealer: Concealer(), carried: recovery
          ) { key($0) })
      }
      return (model, try store.load())
    }

    // First window missing; the others answer out of order, a new window among them.
    var (live, saved) = try restart([c, newcomer, b])
    #expect(live.space(two)?.windows == [b, c, newcomer])
    #expect(saved.spaces[1].windows == [a, b, c, newcomer].map { key($0) })
    #expect(saved.spaces[1].floating == [key(b)])
    #expect(Set(saved.spaces[1].tiled) == Set([a, c, newcomer].map { key($0) }))
    #expect(saved.hidden.map(\.window) == [a, b, c].map { key($0) })
    #expect(saved.hidden.map(\.restore) == restores)

    // Interrupted again: now the first and the middle are missing, and the user moves the new
    // window ahead of C.
    (live, saved) = try restart([newcomer, c]) { $0.reorder(newcomer, to: 0) }
    #expect(live.space(two)?.windows == [newcomer, c])
    #expect(saved.spaces[1].windows == [a, b, newcomer, c].map { key($0) })
    #expect(saved.spaces[1].floating == [key(b)])
    #expect(saved.hidden.map(\.restore) == restores)

    // Everything answers, in yet another order: the saved order and float come back, once each.
    (live, saved) = try restart([c, b, newcomer, a])
    #expect(live.space(two)?.windows == [a, b, newcomer, c])
    #expect(live.space(two)?.floating == [b])
    #expect(saved.spaces[1].windows == [a, b, newcomer, c].map { key($0) })
    #expect(saved.spaces.flatMap(\.windows).count == 4)
    #expect(saved.hidden.map(\.restore) == restores)
  }

  @Test(arguments: [false, true])
  func lateFloatKeepsItsSlotAfterANewWindowMovesFirst(interrupted: Bool) throws {
    let (a, b, c) = (notes1, notes2, terminal)
    let x = WindowID(pid: 50, number: 501)
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    var model = SpaceModel(names: ["One", "Two"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    var state = RecoveryState()
    state.spaces = [
      .init(id: one.rawValue, windows: [key(a), key(b), key(c)], floating: [key(b)])
    ]
    state.hidden = [.init(window: key(b), restore: window)]
    var recovery = Recovery(state)
    for id in [c, a, x] {
      let rule = Adoption.place(space: id == x ? one : two, floating: false)
      #expect(recovery.adopt(id, key: key(id), as: rule, in: &model))
    }
    model.reorder(x, to: 0)
    try store.save(snapshot(model, Concealer(), recovery))
    let expected = [x, a, b, c]
    #expect(try store.load().spaces[0].windows == expected.map { key($0) })
    if interrupted {
      recovery = Recovery(try store.load())
      model = SpaceModel(names: ["One", "Two"])
      for id in [c, x, a] { #expect(recovery.place(id, key: key(id), in: &model)) }
    }
    #expect(recovery.adopt(b, key: key(b), as: .place(space: two, floating: false), in: &model))
    #expect(model.space(one)?.windows == expected)
    #expect(model.space(one)?.floating == [b])
    model.move(a, to: two)
    try store.save(snapshot(model, Concealer(), recovery))
    let saved = try store.load()
    #expect(saved.spaces[0].windows == [key(x), key(b), key(c)])
    #expect(saved.spaces[1].windows == [key(a)])
    #expect(saved.hidden == state.hidden)
  }

  @Test func aReusedPidOrWindowNumberIsNeverTouched() {
    let client = FakeClient([notes1: window, notes2: window])
    var recovery = Recovery(crashedSession([notes1, notes2], screens: [laptop], client: client))
    // Same pid and number, but a process that started later.
    let impostor = key(notes1, started: 2000)
    var model = SpaceModel(names: ["One", "Two"])
    #expect(!recovery.place(notes1, key: impostor, in: &model))
    #expect(model.spaceID(containing: notes1) == nil)
    var concealer = Concealer()
    client.stateReads = []
    let taken = recovery.retry(
      live: { $0 == impostor }, now: 0, concealer: &concealer, screens: [laptop], client: client)
    #expect(taken.isEmpty && client.stateReads.isEmpty)
    // notes1's process was replaced; notes2's still runs but the window server lost the window.
    recovery.prune(started: { _ in 2000 }, alive: [notes1, notes2])
    #expect(recovery.leftover.hidden.isEmpty)
    var other = Recovery(crashedSession([notes1, notes2], screens: [laptop], client: client))
    other.prune(started: { _ in 1000 }, alive: [notes1])
    #expect(other.leftover.hidden.map(\.window) == [key(notes1)])
    #expect(other.leftover.spaces[1].windows == [key(notes1)])
    // An unreadable window list verifies nothing, so every record and Space entry stays.
    var unread = Recovery(crashedSession([notes1, notes2], screens: [laptop], client: client))
    let before = unread.leftover
    unread.prune(started: { _ in 1000 }, alive: nil)
    #expect(unread.leftover == before)
    unread.prune(started: { _ in 2000 }, alive: nil)
    #expect(!unread.leftover.holdsWindows)
  }

  @Test func resumeKeepsAHiddenHostStillListedByAccessibility() {
    let client = FakeClient([notes1: window, notes2: window])
    let state = crashedSession([notes1, notes2], screens: [laptop], client: client)
    var recovery = Recovery(state)
    let alive = recovery.leftover.includingHiddenHosts(in: []) { $0 == notes2 }
    recovery.prune(started: { _ in 1000 }, alive: alive)
    #expect(recovery.leftover.hidden == state.hidden.filter { $0.window.id == notes2 })
    #expect(recovery.leftover.spaces[1].windows == [key(notes2)])
    recovery.prune(started: { _ in 2000 }, alive: alive)
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test func unavailableStartKeepsMembershipFloatAndRestoreTogether() {
    var model = SpaceModel(names: ["One"])
    var state = RecoveryState()
    let id = key(notes1)
    state.spaces = [.init(id: model.focusedSpace.rawValue, windows: [id], floating: [id])]
    state.hidden = [.init(window: id, restore: window)]
    var recovery = Recovery(state)
    var first = true
    recovery.prune(
      started: { _ in
        defer { first = false }
        return first ? nil : 2000
      }, alive: [notes1])
    #expect(recovery.leftover == state)
    #expect(recovery.place(notes1, key: id, in: &model))
    #expect(model.spaces[0].floating == [notes1])
    #expect(snapshot(model, Concealer(), recovery).hidden == state.hidden)
  }

  @Test func stillParkedWindowStaysHiddenThenComesBackExactly() {
    let client = FakeClient([notes1: window])
    let state = crashedSession([notes1], screens: [laptop], client: client)
    var concealer = Concealer()
    #expect(concealer.adopt(state.hidden[0], screens: [laptop], client: client) == .success(true))
    #expect(hidden(client.frames[notes1]!, [laptop]))
    #expect(ok(concealer.reveal(notes1, screens: [laptop], client: client)))
    #expect(client.frames[notes1] == window)
    #expect(concealer.concealed.isEmpty)
  }

  @Test func crashBeforeTheHideLeavesTheWindowAlone() {
    let client = FakeClient([notes1: window])
    let record = RecoveryRecord(window: key(notes1), restore: window)
    var concealer = Concealer()
    #expect(concealer.adopt(record, screens: [laptop], client: client) == .success(false))
    #expect(client.frameWrites.isEmpty)
    #expect(concealer.concealed.isEmpty)
  }

  @Test(arguments: [false, true])
  func savedMinimizeFlagOnlyDiscardsOldDockHides(minimized: Bool) throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let entry = #"{"number":201,"pid":20,"started":1000}"#
    let json = """
      {"spaces":[{"id":1,"windows":[\(entry)],"floating":[],"tiled":[\(entry)],\
      "attached":[],"anchors":[],"stackGroups":[]}],"shown":1,\
      "hidden":[{"window":\(entry),"restore":[[100,100],[800,600]],"minimized":\(minimized)}]}
      """
    try Data(json.utf8).write(to: url)
    let state = try RecoveryStore(url: url).load()
    #expect(state.spaces.first?.windows == [key(notes1)] && state.shown == 1)
    let record = RecoveryRecord(window: key(notes1), restore: window)
    #expect(state.hidden == (minimized ? [] : [record]))
    guard minimized else { return }

    let client = FakeClient([notes1: window.offsetBy(dx: 2000, dy: 0)])
    var recovery = Recovery(state)
    var concealer = Concealer()
    let paused = recovery.revealForPause(
      live: { _ in true }, concealer: &concealer, appHidden: { _ in false },
      screens: [laptop], client: client)
    let quit = recovery.revealAll(
      live: { _ in true }, now: 0, concealer: &concealer, screens: [laptop], client: client)
    #expect(paused.isEmpty && quit.isEmpty)
    #expect(UpdateRelaunch.unmanaged(access: false, held: nil, recorded: state) == .shown)
    #expect(client.stateReads.isEmpty && client.frameWrites.isEmpty)
  }

  @Test func pendingMoveDoesNotClaimAUserMinimize() throws {
    let client = FakeClient([notes1: window])
    client.minimized = [notes1]
    let record = RecoveryRecord(window: key(notes1), restore: window)
    var concealer = Concealer()
    #expect(try concealer.adopt(record, screens: [laptop], client: client).get())
    try concealer.reveal(notes1, screens: [laptop], client: client).get()
    #expect(client.minimized == [notes1])
  }

  @Test func windowTheUserMinimizedAfterParkingStaysMinimized() {
    let client = FakeClient([notes1: window])
    let state = crashedSession([notes1], screens: [laptop], client: client)
    client.minimized = [notes1]
    var concealer = Concealer()
    #expect(concealer.adopt(state.hidden[0], screens: [laptop], client: client) == .success(true))
    #expect(ok(concealer.reveal(notes1, screens: [laptop], client: client)))
    #expect(client.minimized == [notes1])
    #expect(client.frames[notes1] == window)
  }

  @Test func disconnectedMonitorWindowComesBackOnARemainingScreen() {
    let onRight = CGRect(x: 2000, y: 100, width: 800, height: 600)
    let client = FakeClient([notes1: onRight])
    let state = crashedSession([notes1], screens: [laptop, right], client: client)
    var concealer = Concealer()
    #expect(concealer.adopt(state.hidden[0], screens: [laptop], client: client) == .success(true))
    #expect(ok(concealer.reveal(notes1, screens: [laptop], client: client)))
    #expect(Concealer.isReachable(client.frames[notes1]!, on: [laptop]))
  }

  @Test func parkedWindowLeftHalfOnScreenIsPutBack() {
    let client = FakeClient([notes1: window])
    let state = crashedSession([notes1], screens: [laptop], client: client)
    client.frames[notes1] = CGRect(x: 1300, y: 100, width: 800, height: 600)
    var concealer = Concealer()
    #expect(concealer.adopt(state.hidden[0], screens: [laptop], client: client) == .success(false))
    #expect(client.frames[notes1] == window)
    #expect(concealer.concealed.isEmpty)
  }

  @Test func recordIsClearedOnlyAfterAVerifiedReveal() {
    let client = FakeClient([notes1: window])
    let state = crashedSession([notes1], screens: [laptop], client: client)
    client.unresponsive = [notes1.pid]
    var concealer = Concealer()
    #expect(
      concealer.adopt(state.hidden[0], screens: [laptop], client: client)
        == .failure(.frame(.unresponsive)))
    client.unresponsive = []
    _ = concealer.adopt(state.hidden[0], screens: [laptop], client: client)
    client.unresponsive = [notes1.pid]
    _ = concealer.reveal(notes1, screens: [laptop], client: client)
    let model = SpaceModel(names: ["One"])
    let saved = RecoveryState(
      model: model, shown: model.focusedSpace, concealer: concealer, key: { key($0) })
    #expect(saved.hidden.map(\.restore) == [window])
  }

  @Test func uncertainHideSurvivesSavesAndARestartOnASmallerScreen() throws {
    let wide = CGRect(x: 600, y: 100, width: 800, height: 600)
    let client = FakeClient([notes1: wide])
    var model = SpaceModel(names: ["One", "Two"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    model.adopt(notes1, into: one)
    var concealer = Concealer()
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    // The pending record is on disk before anything moves.
    try store.save(
      RecoveryState(
        model: model, shown: two, concealer: concealer, pending: [notes1: wide],
        key: { key($0) }))
    let record = RecoveryRecord(window: key(notes1), restore: wide)
    #expect(try store.load().hidden == [record])

    client.failAt[notes1] = [.read: [1, 2]]
    let report = concealer.switchSpaces(
      conceal: [notes1], reveal: [], screens: [laptop], client: client)
    #expect(report.failure?.stranded == [notes1])
    // Every later save (publish, the switch's failure report, quit) keeps that one record.
    for _ in 0..<2 {
      try store.save(
        RecoveryState(model: model, shown: one, concealer: concealer, key: { key($0) }))
      #expect(try store.load().hidden == [record])
    }

    // Restart on a smaller screen with a healthy app.
    client.failAt = [:]
    let small = screen(6, 0, 0, 1024, 640)
    #expect(!Concealer.isReachable(wide, on: [small]))
    var recovery = Recovery(try store.load())
    var relaunched = Concealer()
    let taken = recovery.retry(
      live: { $0 == key(notes1) }, now: 0, concealer: &relaunched, screens: [small],
      client: client)
    #expect(taken == [notes1: true])
    try relaunched.reveal(notes1, screens: [small], client: client).get()
    #expect(Concealer.isReachable(client.frames[notes1]!, on: [small]))
    #expect(relaunched.concealed.isEmpty)
  }

  @Test func unreadableRecoveryIsNeverTakenForAnEmptySession() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    #expect(SessionStart.resume(store) == .manage(RecoveryState()))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for damage in ["{ not json", #"{"spaces": 7}"#] {
      try Data(damage.utf8).write(to: store.url)
      #expect(throws: RecoveryStore.Unreadable.self) { try store.load() }
      guard case .hold = SessionStart.resume(store) else {
        Issue.record("\(damage) started a session")
        continue
      }
      let ids = SpaceModel(names: ["One", "Two"]).spaceOrder
      #expect(throws: RecoveryStore.Unreadable.self) { try store.moveSpaces([ids[1]: ids[0]]) }
      #expect(try Data(contentsOf: store.url) == Data(damage.utf8))
    }
    try store.save(RecoveryState())
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: store.url.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o644], ofItemAtPath: store.url.path)
    }
    #expect(throws: RecoveryStore.Unreadable.self) { try store.load() }
  }

  @Test func emergencyRestoreShowsHiddenWindowsAndKeepsEveryMembership() throws {
    let client = FakeClient([notes1: window, notes2: window])
    var state = crashedSession([notes1, notes2], screens: [laptop], client: client)
    // terminal's window is gone for now; its record must survive the restore.
    state.hidden.append(RecoveryRecord(window: key(terminal), restore: window, parked: window))
    state.spaces[1].windows.append(key(terminal))
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try store.save(state)
    let before = try Data(contentsOf: store.url)
    #expect(!Concealer.isReachable(client.frames[notes1]!, on: [laptop]))

    // A process that replaced notes' pid is never touched, even without a window list.
    client.stateReads = []
    var impostor = state
    #expect(
      impostor.restoreHidden(screens: [laptop], started: { _ in 2000 }, client: client).isEmpty)
    #expect(impostor.hidden.isEmpty && impostor.spaces == state.spaces)
    #expect(client.stateReads.isEmpty)
    #expect(try Data(contentsOf: store.url) == before)

    var restored = try store.load()
    let back = restored.restoreHidden(screens: [laptop], started: { _ in 1000 }, client: client)
    #expect(back == [key(notes1), key(notes2)])
    #expect(client.frames[notes1] == window && client.frames[notes2] == window)
    #expect(restored.spaces == state.spaces)
    #expect(restored.shown == state.shown)
    #expect(restored.hidden.map(\.window) == [key(terminal)])
  }

  @Test func heldRestoreForgetsExitedAppsAndCountsOnlyLiveRestores() {
    let client = FakeClient([notes1: window, terminal: window, notes2: window])
    var state = crashedSession([notes1, terminal, notes2], screens: [laptop], client: client)
    let spaces = state.spaces
    client.stateReads = []
    let back = state.restoreHidden(
      screens: [laptop], started: { $0 == terminal.pid ? nil : 1000 }, alive: [notes1, notes2],
      client: client)
    #expect(back == [key(notes1), key(notes2)])
    #expect(state.hidden.isEmpty && state.spaces == spaces)
    #expect(client.frames[notes1] == window && client.frames[notes2] == window)
    #expect(!client.stateReads.contains(terminal))
  }

  @Test func heldRestoreSavesOnlyProvenClosuresWhenNoOwnerAnswers() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    let client = FakeClient([notes1: window, terminal: window])
    let state = crashedSession([notes1, terminal], screens: [laptop], client: client)
    try store.save(state)
    client.stateReads = []
    func restore(_ alive: Set<WindowID>?) throws -> String {
      try store.restoreRecorded { saved in
        saved.restoreHidden(screens: [laptop], started: { _ in nil }, alive: alive, client: client)
      } onSaveError: {
        Issue.record($0)
      }
    }
    #expect(try restore(nil) == "Restored 0 hidden windows; 2 could not be restored yet")
    #expect(try store.load() == state)
    #expect(try restore([notes1]) == "Restored 0 hidden windows; 1 could not be restored yet")
    let kept = try store.load()
    #expect(kept.hidden == state.hidden.filter { $0.window.id == notes1 })
    #expect(kept.spaces == state.spaces)
    #expect(try restore([]) == "No hidden windows to restore")
    #expect(try store.load().hidden.isEmpty)
    #expect(client.stateReads.isEmpty)
  }

  /// A relaunch after a crash: notes1 and notes2 (one app) and terminal were parked on the
  /// hidden Space Two, and every window is listed again in its saved place.
  private func relaunch(_ client: FakeClient, screens: [ScreenArea] = [laptop])
    -> (Recovery, SpaceModel)
  {
    var recovery = Recovery(
      crashedSession([notes1, notes2, terminal], screens: screens, client: client))
    var model = SpaceModel(names: ["One", "Two"])
    for id in [notes1, notes2, terminal] { _ = recovery.place(id, key: key(id), in: &model) }
    client.stateReads = []
    return (recovery, model)
  }

  private func live(_ ids: [WindowID]) -> (WindowKey) -> Bool {
    let keys = Set(ids.map { key($0) })
    return { keys.contains($0) }
  }

  private func snapshot(_ model: SpaceModel, _ concealer: Concealer, _ recovery: Recovery)
    -> RecoveryState
  {
    RecoveryState(
      model: model, shown: model.spaceOrder[0], concealer: concealer, carried: recovery,
      key: { key($0) })
  }

  @Test func retryProbesOnlyDueWindowsWithAvailableOwners() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (recovery, _) = relaunch(client)
    var concealer = Concealer()
    var now = 0.0
    let gated = GatedClient(client, gate: OwnerGate(clock: { now }))
    var probes: [WindowID] = []
    func retry(force: Bool = false) -> [WindowID: Bool] {
      probes.removeAll()
      return recovery.retry(
        live: { key in
          probes.append(key.id)
          return true
        }, now: now, force: force, concealer: &concealer, screens: [laptop], client: gated)
    }

    client.rejectedState = notes1
    client.unresponsive = [terminal.pid]
    #expect(retry() == [notes2: true])
    #expect(probes == [notes1, notes2, terminal])
    now = 2
    #expect(retry().isEmpty && probes.isEmpty)
    now = 4
    #expect(retry().isEmpty && probes == [notes1])
    #expect(recovery.leftover.hidden.map(\.window.id) == [notes1, terminal])
    client.rejectedState = nil
    client.unresponsive = []
    #expect(retry(force: true) == [notes1: true])
    #expect(probes == [notes1])
    now = OwnerGate.cooldown
    #expect(retry() == [terminal: true])
    #expect(probes == [terminal] && recovery.leftover.hidden.isEmpty)
  }

  @Test(arguments: [false, true])
  func timeoutExtendsOnlyAListedSiblingsExistingBackoff(missingAtFour: Bool) {
    let client = FakeClient([notes1: window, notes2: window])
    var recovery = Recovery(crashedSession([notes1, notes2], screens: [laptop], client: client))
    var concealer = Concealer()
    var lookups: [WindowID] = []
    func retry(_ now: Double) -> [WindowID: Bool] {
      lookups.removeAll()
      client.stateReads.removeAll()
      return recovery.retry(
        live: { key in
          lookups.append(key.id)
          return key.id == notes1 || (now >= 2 && !(missingAtFour && now == 4))
        }, now: now, concealer: &concealer, screens: [laptop], client: client)
    }

    client.rejectedState = notes1
    #expect(retry(0).isEmpty && client.stateReads == [notes1])
    client.rejectedState = notes2
    #expect(retry(2).isEmpty && client.stateReads == [notes2])
    client.rejectedState = nil
    client.unresponsive = [notes1.pid]
    #expect(retry(4).isEmpty && lookups == [notes1, notes2] && client.stateReads == [notes1])
    client.unresponsive = []
    if missingAtFour {
      #expect(retry(6) == [notes2: true])
      #expect(lookups == [notes2] && client.stateReads == [notes2])
      #expect(recovery.leftover.hidden.map(\.window.id) == [notes1])
      #expect(retry(12) == [notes1: true])
    } else {
      #expect(retry(6).isEmpty && lookups.isEmpty && client.stateReads.isEmpty)
      #expect(recovery.leftover.hidden.map(\.window.id) == [notes1, notes2])
      #expect(retry(12) == [notes1: true, notes2: true])
    }
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test(arguments: [false, true])
  func onlyListedSiblingsInheritTimeoutDuringCooldown(missingAtSix: Bool) {
    let client = FakeClient([notes1: window, notes2: window])
    var recovery = Recovery(crashedSession([notes1, notes2], screens: [laptop], client: client))
    var concealer = Concealer()
    var now = 0.0
    let gated = GatedClient(client, gate: OwnerGate(clock: { now }))
    var lookups: [WindowID] = []
    func retry(_ time: Double) -> [WindowID: Bool] {
      now = time
      lookups.removeAll()
      client.stateReads.removeAll()
      return recovery.retry(
        live: { key in
          lookups.append(key.id)
          return !(missingAtSix && now == 6 && key.id == notes2)
        }, now: now, concealer: &concealer, screens: [laptop], client: gated)
    }

    client.unresponsive = [notes1.pid]
    for time in [0.0, 6] {
      #expect(retry(time).isEmpty)
      #expect(lookups == [notes1, notes2] && client.stateReads == [notes1])
      #expect(retry(time + 2).isEmpty && lookups.isEmpty && client.stateReads.isEmpty)
      #expect(retry(time + 4).isEmpty && lookups.isEmpty && client.stateReads.isEmpty)
    }
    client.unresponsive = []
    if missingAtSix {
      #expect(retry(12) == [notes2: true])
      #expect(lookups == [notes2] && client.stateReads == [notes2])
      #expect(recovery.leftover.hidden.map(\.window.id) == [notes1])
      #expect(retry(14) == [notes1: true])
    } else {
      #expect(retry(12).isEmpty && lookups.isEmpty && client.stateReads.isEmpty)
      #expect(gated.isAvailable(notes1.pid))
      #expect(recovery.leftover.hidden.map(\.window.id) == [notes1, notes2])
      #expect(retry(14) == [notes1: true, notes2: true])
    }
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test func gatedPlacementKeepsTheSiblingDueWhenTheOwnerRecovers() throws {
    let parked = window.offsetBy(dx: 2000, dy: 0)
    let client = FakeClient([notes1: parked, notes2: parked])
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    let desktop = TestDesktop(GatedClient(client, gate: gate), screens: [laptop])
    var probes: [WindowID] = []
    desktop.placement = { id in
      probes.append(id)
      return gate.ask(id.pid) { .success(true) }
    }
    var state = RecoveryState()
    state.hidden = try [notes1, notes2].map { id in
      RecoveryRecord(window: try #require(desktop.key(id)), restore: window, parked: parked)
    }
    var recovery = Recovery(state)
    var session = SpaceSession(model: SpaceModel(names: ["One"]))
    func retry(_ time: Double) -> Bool {
      now = time
      probes.removeAll()
      client.stateReads.removeAll()
      return session.retryRecovery(&recovery, now: now, settling: false, desktop: desktop)
    }

    client.unresponsive = [notes1.pid]
    for time in [0.0, 6] {
      #expect(!retry(time))
      #expect(probes == [notes1] && client.stateReads == [notes1])
      #expect(!retry(time + 2) && probes.isEmpty && client.stateReads.isEmpty)
      #expect(!retry(time + 4) && probes.isEmpty && client.stateReads.isEmpty)
    }
    client.unresponsive = []
    #expect(retry(12))
    #expect(probes == [notes2] && client.stateReads == [notes2])
    #expect(recovery.leftover.hidden.map(\.window.id) == [notes1])
    #expect(retry(14))
    #expect(probes == [notes1] && client.stateReads == [notes1])
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test func failedFirstReadIsRetriedWithoutANewListing() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (recovery, model) = relaunch(client)
    let order = model.space(model.spaceOrder[1])?.windows
    let parked = client.frames
    let writes = client.frameWrites.count
    let listed = live([notes1, notes2, terminal])
    var concealer = Concealer()
    // Notes times out on the first read: one try for the app, not one per window.
    client.unresponsive = [notes1.pid]
    var taken = recovery.retry(
      live: listed, now: 0, concealer: &concealer, screens: [laptop], client: client)
    #expect(taken == [terminal: true])
    #expect(client.stateReads.filter { $0.pid == notes1.pid } == [notes1])
    let saved = snapshot(model, concealer, recovery)
    #expect(saved.hidden.map(\.window) == [key(terminal), key(notes1), key(notes2)])
    #expect(saved.hidden.allSatisfy { $0.restore == window })

    // Notes answers again, but the listing is identical: no added event comes.
    client.unresponsive = []
    let reads = client.stateReads.count
    for now in [2.0, 3.9] {
      taken = recovery.retry(
        live: listed, now: now, concealer: &concealer, screens: [laptop], client: client)
      #expect(taken.isEmpty)
    }
    #expect(client.stateReads.count == reads)
    taken = recovery.retry(
      live: listed, now: 4, concealer: &concealer, screens: [laptop], client: client)
    #expect(taken == [notes1: true, notes2: true])
    #expect(recovery.leftover.hidden.isEmpty)
    // Still parked on the hidden Space, in its order, with the frames from before the crash.
    #expect(client.frames == parked && client.frameWrites.count == writes)
    #expect(model.space(model.spaceOrder[1])?.windows == order)
    #expect(concealer.concealed.values.allSatisfy { $0.restore == window })
    #expect(snapshot(model, concealer, recovery).hidden.count == 3)
    // Resolved records are not tried again.
    let resolved = client.stateReads.count
    taken = recovery.retry(
      live: listed, now: 100, concealer: &concealer, screens: [laptop], client: client)
    #expect(taken.isEmpty && client.stateReads.count == resolved)
  }

  @Test(arguments: [false, true])
  func rejectedStateBacksOffOnlyThatWindow(reversed: Bool) {
    let client = FakeClient([notes1: window, notes2: window.offsetBy(dx: 100, dy: 0)])
    var state = crashedSession([notes1, notes2], screens: [laptop], client: client)
    if reversed { state.hidden.reverse() }
    var recovery = Recovery(state)
    var concealer = Concealer()
    let listed = live([notes1, notes2])
    var now = 0.0
    let gated = GatedClient(client, gate: OwnerGate(clock: { now }))
    client.rejectedState = notes1
    client.stateReads = []
    client.frameWrites = []
    func retry() -> [WindowID: Bool] {
      recovery.retry(
        live: listed, now: now, concealer: &concealer, screens: [laptop], client: gated)
    }

    #expect(retry() == [notes2: true])
    #expect(client.stateReads == state.hidden.map(\.window.id))
    #expect(recovery.pending(live: listed) == [notes1])
    client.stateReads = []
    for t in [1.0, 4, 5, 11] {
      now = t
      #expect(retry().isEmpty)
    }
    #expect(client.stateReads == [notes1])
    client.rejectedState = nil
    now = 12
    #expect(retry() == [notes1: true])
    #expect(recovery.leftover.hidden.isEmpty && client.frameWrites.isEmpty)
    #expect(concealer.concealed[notes1]?.restore == window)
  }

  @Test(arguments: [false, true])
  func showAllAndQuitKeepOnlyTheRejectedFrame(reversed: Bool) throws {
    let other = window.offsetBy(dx: 100, dy: 0)
    let client = FakeClient([notes1: window, notes2: other])
    var state = crashedSession([notes1, notes2], screens: [laptop], client: client)
    let unresolved = state.hidden.filter { $0.window == key(notes1) }
    if reversed { state.hidden.reverse() }
    var recovery = Recovery(state)
    var concealer = Concealer()
    let model = SpaceModel(names: ["One", "Two"])
    let gated = GatedClient(client, gate: OwnerGate(clock: { 0 }))
    client.rejectedFrame = notes1
    client.frameWrites = []
    // Show All, then quit before the rejected window's normal retry is due.
    for now in [0.0, 1] {
      let kept = recovery.revealAll(
        live: live([notes1, notes2]), now: now, concealer: &concealer,
        screens: [laptop], client: gated)
      #expect(kept == [notes1])
      #expect(client.frameWrites == [notes2] && client.frames[notes2] == other)
      #expect(concealer.concealed.isEmpty)
    }
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try store.save(snapshot(model, concealer, recovery))
    #expect(try store.load().hidden == unresolved)
  }

  @Test func unavailableOwnerWaitsLongerEachTime() {
    #expect((0...7).map(Recovery.retryDelay(after:)) == [2, 4, 8, 16, 32, 64, 64, 64])
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (recovery, _) = relaunch(client)
    var concealer = Concealer()
    client.unresponsive = [notes1.pid]
    var tries: [Double] = []
    for now in stride(from: 0.0, through: 120, by: 2) {
      let reads = client.stateReads.count
      _ = recovery.retry(
        live: live([notes1, notes2]), now: now, concealer: &concealer, screens: [laptop],
        client: client)
      if client.stateReads.count > reads { tries.append(now) }
      #expect(client.stateReads.count - reads <= 1)
    }
    #expect(tries == [0, 4, 12, 28, 60, 124].filter { $0 <= 120 })
    #expect(recovery.leftover.hidden.count == 3)
  }

  @Test func showAllRevealsUnresolvedWindowsAndReportsTheRest() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (recovery, _) = relaunch(client)
    let listed = live([notes1, notes2, terminal])
    var concealer = Concealer()
    client.unresponsive = [notes1.pid]
    _ = recovery.retry(
      live: listed, now: 0, concealer: &concealer, screens: [laptop], client: client)
    // Before the retry is due, Show All tries again and reports what stayed hidden.
    var kept = recovery.revealAll(
      live: listed, now: 1, concealer: &concealer,
      screens: [laptop], client: client)
    #expect(kept == [notes1, notes2])
    #expect(client.frames[terminal] == window && concealer.concealed.isEmpty)
    #expect(recovery.leftover.hidden.map(\.window) == [key(notes1), key(notes2)])
    #expect(client.stateReads.filter { $0.pid == notes1.pid }.count == 2)
    client.unresponsive = []
    kept = recovery.revealAll(
      live: listed, now: 2, concealer: &concealer,
      screens: [laptop], client: client)
    #expect(kept.isEmpty && recovery.leftover.hidden.isEmpty && concealer.concealed.isEmpty)
    #expect(client.frames[notes1] == window && client.frames[notes2] == window)
  }

  @Test func troubleCountsPendingThenClearsOnceTakenOverAndNeverCountsParking() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (recovery, _) = relaunch(client)
    let listed = live([notes1, notes2, terminal])
    var concealer = Concealer()
    func trouble(cooling: [Int32] = []) -> TroubleState {
      TroubleState(
        cooling: cooling, concealer: concealer, pending: recovery.pending(live: listed),
        name: { $0 == notes1.pid ? "Notes" : "Terminal" })
    }
    // Back but not taken over yet: all three may be off screen.
    #expect(trouble().unresolved.count == 3)
    // A window that is not listed yet is no current problem.
    #expect(recovery.pending(live: live([terminal])) == [terminal])

    // Notes times out: its two windows stay pending; terminal is now intentionally parked.
    client.unresponsive = [notes1.pid]
    _ = recovery.retry(
      live: listed, now: 0, concealer: &concealer, screens: [laptop], client: client)
    #expect(concealer.concealed[terminal] != nil)
    var now = trouble(cooling: [notes1.pid, notes1.pid])
    #expect(now.unresponsive == [notes1.pid: "Notes"])
    #expect(now.unresolved == [notes1: "Notes", notes2: "Notes"])
    #expect(
      AppTrouble.notices(access: .running, trouble: now) == [
        "Not responding: Notes. Ballast leaves it alone and retries by itself.",
        "2 windows from Notes may still be hidden. Choose Retry Restore.",
      ])
    // Suspended: the stale session is not presented as current.
    #expect(AppTrouble.notices(access: .suspended, trouble: now).isEmpty)

    // Notes answers; the due retry takes both over, still parked on their hidden Space.
    client.unresponsive = []
    _ = recovery.retry(
      live: listed, now: 4, concealer: &concealer, screens: [laptop], client: client)
    #expect(concealer.concealed.count == 3)
    now = trouble()
    #expect(now == TroubleState())
    #expect(AppTrouble.notices(access: .running, trouble: now).isEmpty)
  }

  @Test func aWindowPendingAndUncertainAtOnceCountsOnceUntilBothResolve() {
    var recovery = Recovery(
      crashedSession([notes1], screens: [laptop], client: FakeClient([notes1: window])))
    // The window is back on screen; this session's hide of it cannot be verified.
    let client = FakeClient([notes1: window])
    client.failAt[notes1] = [.read: [1, 2]]
    var concealer = Concealer()
    _ = concealer.switchSpaces(conceal: [notes1], reveal: [], screens: [laptop], client: client)
    #expect(concealer.concealed[notes1]?.method == .unverified)
    func trouble() -> TroubleState {
      TroubleState(
        cooling: [], concealer: concealer, pending: recovery.pending(live: live([notes1])),
        name: { _ in "Notes" })
    }
    #expect(trouble().unresolved == [notes1: "Notes"])

    // A verified reveal resolves this session's hide; the earlier record still waits.
    client.failAt = [:]
    #expect(ok(concealer.reveal(notes1, screens: [laptop], client: client)))
    #expect(trouble().unresolved == [notes1: "Notes"])
    // Taking it over finds it on screen: nothing is left to report.
    #expect(
      recovery.retry(
        live: live([notes1]), now: 0, concealer: &concealer, screens: [laptop], client: client)
        == [notes1: false])
    #expect(trouble() == TroubleState())
  }

  @Test(arguments: [false, true])
  func forcedRestoreRespectsCooldownAcrossUnknownStart(unknownAtTimeout: Bool) {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (recovery, _) = relaunch(client)
    let records = recovery.leftover.hidden.filter { $0.window.pid == notes1.pid }
    let listed = live([notes1, notes2, terminal])
    var concealer = Concealer()
    var now = 0.0
    var start: Double? = unknownAtTimeout ? nil : 1000
    let gate = OwnerGate(clock: { now }, started: { _ in start })
    let gated = GatedClient(client, gate: gate)
    func reveal() -> [WindowID] {
      recovery.revealAll(
        live: listed, now: now, concealer: &concealer,
        screens: [laptop], client: gated)
    }

    client.unresponsive = [notes1.pid]
    #expect(reveal() == [notes1, notes2])
    #expect(client.frames[terminal] == window)
    now = 1
    start = unknownAtTimeout ? 1000 : nil
    #expect(gate.cooling == [notes1.pid])
    start = 1000
    #expect(reveal() == [notes1, notes2])
    #expect(client.stateReads == [notes1, terminal])
    #expect(gate.cooling == [notes1.pid])
    #expect(recovery.leftover.hidden == records)

    now = OwnerGate.cooldown
    client.unresponsive = []
    #expect(gate.cooling.isEmpty)
    #expect(reveal().isEmpty)
    #expect(client.frames[notes1] == window && client.frames[notes2] == window)
  }

  @Test func ownerCoolingDownIsSkippedWithoutCountingFailures() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (recovery, _) = relaunch(client)
    var now = 0.0
    let gated = GatedClient(client, gate: OwnerGate(clock: { now }))
    let listed = live([notes1, notes2, terminal])
    var concealer = Concealer()
    // Other work (a tile pass) timed out on Notes just before.
    client.unresponsive = [notes1.pid]
    _ = gated.frame(of: notes1)
    // Show All while it cools down: nothing reaches Notes and its windows are reported.
    now = 1
    let kept = recovery.revealAll(
      live: listed, now: now, concealer: &concealer,
      screens: [laptop], client: gated)
    #expect(kept == [notes1, notes2])
    #expect(client.stateReads == [terminal] && client.frames[terminal] == window)
    #expect(recovery.leftover.hidden.map(\.window) == [key(notes1), key(notes2)])
    // Notes answers again but is not asked before the cooldown ends; the skipped tries are
    // no failures, so nothing pushes its records' next try back.
    client.unresponsive = []
    client.stateReads = []
    for t in [2.0, 3, 4, 4.9] {
      now = t
      #expect(
        recovery.retry(
          live: listed, now: t, concealer: &concealer, screens: [laptop], client: gated
        ).isEmpty)
    }
    #expect(client.stateReads.isEmpty)
    now = OwnerGate.cooldown
    let taken = recovery.retry(
      live: listed, now: now, concealer: &concealer, screens: [laptop], client: gated)
    #expect(taken == [notes1: true, notes2: true] && recovery.leftover.hidden.isEmpty)
  }

  @Test func quitSavesWhatCouldNotBeShownForTheNextSession() throws {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (recovery, model) = relaunch(client)
    var concealer = Concealer()
    client.unresponsive = [notes1.pid]
    let kept = recovery.revealAll(
      live: live([notes1, notes2, terminal]), now: 0, concealer: &concealer,
      screens: [laptop], client: client)
    #expect(kept == [notes1, notes2])
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try store.save(snapshot(model, concealer, recovery))
    let next = Recovery(try store.load())
    #expect(next.leftover.hidden.map(\.window) == [key(notes1), key(notes2)])
    #expect(next.leftover.hidden.allSatisfy { $0.restore == window && $0.parked != nil })
  }

  @Test func closedOrReplacedWindowsAreNotRetried() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (recovery, _) = relaunch(client)
    var concealer = Concealer()
    // notes' pid now belongs to a later process: its records never match its windows.
    let reused = Set([key(notes1, started: 2000), key(notes2, started: 2000)])
    var taken = recovery.retry(
      live: { reused.contains($0) }, now: 0, concealer: &concealer, screens: [laptop],
      client: client)
    #expect(taken.isEmpty && client.stateReads.isEmpty)
    // Notes' PID was reused. Terminal's start is unknown, but its window is confirmed gone.
    recovery.prune(started: { $0 == notes1.pid ? 2000 : nil }, alive: [notes1, notes2])
    #expect(recovery.leftover.hidden.isEmpty)
    let kept = recovery.revealAll(
      live: { _ in true }, now: 0, concealer: &concealer,
      screens: [laptop], client: client)
    #expect(kept.isEmpty && client.stateReads.isEmpty)
    taken = recovery.retry(
      live: { _ in true }, now: 10, concealer: &concealer, screens: [laptop], client: client)
    #expect(taken.isEmpty)
  }

  @Test func retriedWindowFromADisconnectedDisplayComesBackOnScreen() {
    let onRight = CGRect(x: 2000, y: 100, width: 800, height: 600)
    let client = FakeClient([notes1: onRight, notes2: onRight, terminal: onRight])
    var (recovery, _) = relaunch(client, screens: [laptop, right])
    var concealer = Concealer()
    client.unresponsive = [notes1.pid]
    let kept = recovery.revealAll(
      live: live([notes1, notes2, terminal]), now: 0, concealer: &concealer,
      screens: [laptop], client: client)
    #expect(kept == [notes1, notes2])
    #expect(Concealer.isReachable(client.frames[terminal]!, on: [laptop]))
    client.unresponsive = []
    let taken = recovery.retry(
      live: live([notes1, notes2]), now: 4, concealer: &concealer, screens: [laptop],
      client: client)
    #expect(taken == [notes1: true, notes2: true])
    #expect(concealer.concealed[notes1]?.restore == onRight)
  }

  @Test func eachWindowIsRecordedOnceWithItsFirstRestoreFrame() {
    let moved = CGRect(x: 0, y: 0, width: 300, height: 200)
    let client = FakeClient([notes1: window, notes2: window])
    var state = crashedSession([notes1, notes2], screens: [laptop], client: client)
    state.hidden.append(RecoveryRecord(window: key(notes1), restore: moved))
    let recovery = Recovery(state)
    #expect(recovery.leftover.hidden.map(\.window) == [key(notes1), key(notes2)])
    #expect(recovery.leftover.hidden.allSatisfy { $0.restore == window })
    // A pending hide of a window still carried keeps the carried frame.
    let model = SpaceModel(names: ["One", "Two"])
    let saved = RecoveryState(
      model: model, shown: model.spaceOrder[0], concealer: Concealer(),
      pending: [notes1: moved], carried: recovery, key: { key($0) })
    #expect(saved.hidden == recovery.leftover.hidden)
  }

  @Test func partlyAdoptedWindowHasOneOwner() {
    let halfOff = CGRect(x: 1300, y: 100, width: 800, height: 600)
    let client = FakeClient([notes1: halfOff])
    var recovery = Recovery(
      crashedSession([notes1], screens: [laptop], client: FakeClient([notes1: window])))
    client.failAt = [notes1: [.write: [0]]]
    var concealer = Concealer()
    let taken = recovery.retry(
      live: live([notes1]), now: 0, concealer: &concealer, screens: [laptop], client: client)
    #expect(taken == [notes1: true])
    #expect(recovery.leftover.hidden.isEmpty)
    let model = SpaceModel(names: ["One", "Two"])
    let saved = snapshot(model, concealer, recovery)
    #expect(saved.hidden.map(\.window) == [key(notes1)])
    #expect(saved.hidden[0].restore == window)
  }

  @Test func showAllRestoresTheParkedFrameButKeepsTheUserMinimize() {
    let client = FakeClient([notes1: window])
    let state = crashedSession([notes1], screens: [laptop], client: client)
    client.minimized = [notes1]
    var recovery = Recovery(state)
    var concealer = Concealer()
    let kept = recovery.revealAll(
      live: live([notes1]), now: 0, concealer: &concealer, screens: [laptop], client: client)
    #expect(kept.isEmpty && client.frames[notes1] == window)
    #expect(client.minimized == [notes1])
  }

  @Test func floatStateIsCarriedThroughSavesSpaceRemovalAndALaterRetryTick() throws {
    var crashed = SpaceModel(configuration: .defaults)
    let (one, two, three) = (crashed.spaceOrder[0], crashed.spaceOrder[1], crashed.spaceOrder[2])
    for id in [notes1, notes2, terminal] { crashed.adopt(id, into: three) }
    crashed.setFloating(notes1, true)
    crashed.setFloating(terminal, true)
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var hiding = Concealer()
    for id in [notes1, notes2, terminal] {
      _ = hiding.conceal(id, screens: [laptop], client: client)
    }
    let state = RecoveryState(model: crashed, shown: one, concealer: hiding, key: { key($0) })
    #expect(state.spaces[2].floating == [key(notes1), key(terminal)])
    #expect(state.spaces[2].tiled == [key(notes2)])

    // Space Three is removed before anything is listed; a save in between keeps the flags.
    var first = Recovery(state)
    var model = SpaceModel(configuration: .defaults)
    var next = Configuration.defaults
    try next.removeSpace(three, into: two)
    first.reconcile(&model, with: next, destinations: [three: two], key: { key($0) })
    var recovery = Recovery(snapshot(model, Concealer(), first))
    #expect(recovery.leftover.spaces[1].floating == [key(notes1), key(terminal)])
    #expect(recovery.leftover.spaces[1].tiled == [key(notes2)])

    // One app's pair, listed in reverse: the saved state beats the fallback both ways.
    #expect(recovery.place(notes2, key: key(notes2), floating: true, in: &model))
    #expect(recovery.place(notes1, key: key(notes1), floating: false, in: &model))
    #expect(model.space(two)?.windows == [notes1, notes2])
    #expect(model.space(two)?.floating == [notes1])
    // terminal is not listed yet: a save carries its flag and its hide once each.
    let between = snapshot(model, Concealer(), recovery)
    #expect(between.spaces[1].windows == [key(notes1), key(notes2), key(terminal)])
    #expect(between.spaces[1].floating == [key(notes1), key(terminal)])
    #expect(between.spaces[1].tiled == [key(notes2)])
    #expect(between.hidden.count == 3)

    // terminal comes back but its first takeover times out; the retry tick resolves it.
    #expect(recovery.place(terminal, key: key(terminal), in: &model))
    var concealer = Concealer()
    let listed = live([notes1, notes2, terminal])
    client.unresponsive = [terminal.pid]
    var taken = recovery.retry(
      live: listed, now: 0, concealer: &concealer, screens: [laptop], client: client)
    #expect(taken == [notes1: true, notes2: true])
    client.unresponsive = []
    taken = recovery.retry(
      live: listed, now: Recovery.retryDelay(after: 1), concealer: &concealer,
      screens: [laptop], client: client)
    #expect(taken == [terminal: true])
    // Taking hides over and showing them leaves every float flag as saved.
    for id in [notes1, notes2, terminal] {
      #expect(ok(concealer.reveal(id, screens: [laptop], client: client)))
    }
    let space = model.space(two)!
    #expect(space.windows == [notes1, notes2, terminal])
    #expect(space.floating == [notes1, terminal])
    let input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), windows: space.windows,
      floating: space.floating)
    #expect(StackLayout.arrange(input).tiles.map(\.window) == [notes2])
    let saved = snapshot(model, concealer, recovery)
    #expect(saved.spaces[1].floating == [key(notes1), key(terminal)])
    #expect(saved.hidden.isEmpty)
  }

  @Test func staleFloatStateIsPrunedAndNeverReachesAReusedPid() {
    var crashed = SpaceModel(names: ["One", "Two"])
    let two = crashed.spaceOrder[1]
    crashed.adopt(notes1, into: two, floating: true)
    crashed.adopt(terminal, into: two, floating: true)
    var recovery = Recovery(
      RecoveryState(
        model: crashed, shown: crashed.spaceOrder[0], concealer: Concealer(), key: { key($0) }))
    var model = SpaceModel(names: ["One", "Two"])
    // A later process with notes' pid and window number gets neither the place nor the flag.
    let reused = key(notes1, started: 2000)
    #expect(!recovery.place(notes1, key: reused, in: &model))
    model.adopt(notes1, into: two)
    #expect(model.space(two)?.floating == [])
    recovery.prune(started: { $0 == notes1.pid ? 2000 : 1000 }, alive: [notes1, terminal])
    #expect(recovery.leftover.spaces[1].windows == [key(terminal)])
    #expect(recovery.leftover.spaces[1].floating == [key(terminal)])
    let saved = RecoveryState(
      model: model, shown: model.spaceOrder[0], concealer: Concealer(),
      carried: recovery, key: { $0 == notes1 ? reused : key($0) })
    #expect(saved.spaces[1].floating == [key(terminal)])
    #expect(saved.spaces[1].tiled == [reused])
  }

  @Test func aWindowThatCannotBeResizedFloatsWhateverItsSavedStateSays() {
    let two = SpaceModel(names: ["One", "Two"]).spaceOrder[1]
    var state = RecoveryState()
    state.spaces = [
      .init(
        id: two.rawValue, windows: [key(notes1), key(notes2)], tiled: [key(notes1), key(notes2)])
    ]
    var recovery = Recovery(state)
    var model = SpaceModel(names: ["One", "Two"])
    #expect(recovery.place(notes1, key: key(notes1), resizable: false, in: &model))
    #expect(recovery.place(notes2, key: key(notes2), in: &model))
    #expect(model.space(two)?.floating == [notes1])
  }
}

/// An update that replaces and relaunches Ballast, driven the way the app drives it: the
/// lifecycle asks for a restore, the session shows its windows and saves what quit saves,
/// and the outcome decides between installing and resuming.
@Suite struct UpdateRelaunchTests {
  let window = CGRect(x: 100, y: 100, width: 800, height: 600)
  let config = Configuration.defaults

  /// A running session: terminal on the shown Space One, notes1 and notes2 parked on Two.
  private func session(_ client: FakeClient) -> (SpaceModel, Concealer) {
    var model = SpaceModel(configuration: config)
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    model.adopt(terminal, into: one)
    for id in [notes1, notes2] { model.adopt(id, into: two) }
    var concealer = Concealer()
    for id in [notes1, notes2] { _ = concealer.conceal(id, screens: [laptop], client: client) }
    #expect(concealer.concealed.count == 2)
    return (model, concealer)
  }

  /// Shows every window for the update and returns the lifecycle's next step, with the
  /// recovery state ending observation saves.
  private func restore(
    _ lifecycle: inout UpdateRelaunch, _ model: SpaceModel, _ concealer: inout Concealer,
    _ recovery: inout Recovery, client: some ConcealClient
  ) -> (UpdateRelaunch.Step, RecoveryState) {
    let held = recovery.revealAll(
      live: { _ in true }, now: 0, concealer: &concealer, screens: [laptop], client: client)
    let saved = RecoveryState(
      model: model, shown: model.spaceOrder[0], concealer: concealer,
      carried: recovery, key: { key($0) })
    let restoration: UpdateRelaunch.Restoration =
      held.isEmpty ? .shown : .hidden(held.map { "pid \($0.pid) #\($0.number)" })
    return (lifecycle.restored(restoration), saved)
  }

  /// The session that starts from `saved` (after a relaunch, or management resuming), with
  /// every window listed again in reverse.
  private func resume(_ saved: RecoveryState) -> (Recovery, SpaceModel) {
    var recovery = Recovery(saved)
    var model = SpaceModel(configuration: config)
    if let shown = recovery.shown { model.focusSpace(shown) }
    for id in [notes2, notes1, terminal] { _ = recovery.place(id, key: key(id), in: &model) }
    return (recovery, model)
  }

  @Test func restoredSessionInstallsAndRelaunchesIntoTheSameSpaces() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (model, concealer) = session(client)
    var recovery = Recovery()
    var lifecycle = UpdateRelaunch()
    #expect(lifecycle.requested() == .restore)
    let (step, saved) = restore(&lifecycle, model, &concealer, &recovery, client: client)
    #expect(step == .install && lifecycle.phase == .installing && lifecycle.deferral == nil)
    #expect(client.frames.values.allSatisfy { $0 == window } && concealer.concealed.isEmpty)
    #expect(saved.hidden.isEmpty)
    #expect(saved.spaces.map(\.id) == config.spaceOrder.map(\.rawValue))

    // The relaunched build starts from that state and the same configuration.
    let (_, relaunched) = resume(saved)
    let (one, two) = (relaunched.spaceOrder[0], relaunched.spaceOrder[1])
    #expect(relaunched.spaceOrder == config.spaceOrder)
    #expect(relaunched.focusedSpace == one)
    #expect(relaunched.space(one)?.windows == [terminal])
    #expect(relaunched.space(two)?.windows == [notes1, notes2])
  }

  @Test(arguments: [false, true])
  func rejectedWindowAloneDefersUpdate(reversed: Bool) {
    let other = window.offsetBy(dx: 100, dy: 0)
    let client = FakeClient([notes1: window, notes2: other])
    var state = crashedSession([notes1, notes2], screens: [laptop], client: client)
    if reversed { state.hidden.reverse() }
    var (recovery, model) = resume(state)
    var concealer = Concealer()
    var lifecycle = UpdateRelaunch()
    let gated = GatedClient(client, gate: OwnerGate(clock: { 0 }))
    client.rejectedState = notes1
    client.frameWrites = []
    #expect(lifecycle.requested() == .restore)
    let (step, saved) = restore(&lifecycle, model, &concealer, &recovery, client: gated)
    #expect(step == .resume)
    #expect(lifecycle.deferral?.contains("#201") == true)
    #expect(lifecycle.deferral?.contains("#202") == false)
    #expect(saved.hidden == state.hidden.filter { $0.window == key(notes1) })
    #expect(client.frameWrites == [notes2] && client.frames[notes2] == other)

    client.rejectedState = nil
    (recovery, model) = resume(saved)
    #expect(lifecycle.requested() == .restore)
    let (retry, after) = restore(&lifecycle, model, &concealer, &recovery, client: gated)
    #expect(retry == .install && after.hidden.isEmpty)
    #expect(client.frameWrites == [notes2, notes1] && client.frames[notes1] == window)
  }

  @Test(arguments: [false, true])
  func repeatedUpdateRequestsRespectOwnerCooldown(reversed: Bool) {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var state = crashedSession([notes1, notes2, terminal], screens: [laptop], client: client)
    if reversed { state.hidden.swapAt(0, 1) }
    let stalled = state.hidden.filter { $0.window.pid == notes1.pid }
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var lifecycle = UpdateRelaunch()
    client.unresponsive = [notes1.pid]
    client.stateReads = []
    client.frameWrites = []
    func request() -> UpdateRelaunch.Step {
      var (recovery, model) = resume(state)
      var concealer = Concealer()
      #expect(lifecycle.requested() == .restore)
      let (step, saved) = restore(
        &lifecycle, model, &concealer, &recovery, client: GatedClient(client, gate: gate))
      state = saved
      return step
    }

    for t in [0.0, 1, OwnerGate.cooldown - 0.1] {
      now = t
      #expect(request() == .resume)
      #expect(state.hidden == stalled)
      #expect(client.stateReads == [stalled[0].window.id, terminal])
      #expect(client.frameWrites == [terminal] && client.frames[terminal] == window)
    }
    now += 1
    client.unresponsive = []
    #expect(request() == .install && state.hidden.isEmpty)
    #expect(client.frames[notes1] == window && client.frames[notes2] == window)
  }

  @Test func unavailableOwnerDefersTheUpdateAndKeepsItsRecords() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (model, concealer) = session(client)
    var recovery = Recovery()
    var now = 0.0
    let gated = GatedClient(client, gate: OwnerGate(clock: { now }))
    // Notes timed out on other work just before: it is cooling down.
    client.unresponsive = [notes1.pid]
    _ = gated.frame(of: notes1)
    client.unresponsive = []
    client.frameWrites = []
    now = 1
    var lifecycle = UpdateRelaunch()
    _ = lifecycle.requested()
    let (step, saved) = restore(&lifecycle, model, &concealer, &recovery, client: gated)
    #expect(step == .resume)
    #expect(client.frameWrites.isEmpty)
    #expect(
      lifecycle.deferral
        == "Update not installed yet: Ballast couldn't show pid 20 #201, pid 20 #202; "
        + "their recovery records are kept. Choose Retry Restore when available, then Install Update. "
        + "Quitting now installs the update without reopening Ballast.")
    #expect(saved.hidden.map(\.window) == [key(notes1), key(notes2)])
    #expect(saved.hidden.allSatisfy { $0.restore == window && $0.parked != nil })
    #expect(saved.spaces[1].windows == [key(notes1), key(notes2)])

    // Management resumes from the saved state; once Notes answers, Install Update retries.
    var (resumed, resumedModel) = resume(saved)
    #expect(resumedModel.space(resumedModel.spaceOrder[1])?.windows == [notes1, notes2])
    var relaunchConcealer = Concealer()
    #expect(lifecycle.requested() == .restore)
    let (retry, after) = restore(
      &lifecycle, resumedModel, &relaunchConcealer, &resumed, client: client)
    #expect(retry == .install && after.hidden.isEmpty)
    #expect(client.frames[notes1] == window && client.frames[notes2] == window)
  }

  @Test func accessibilityLostDuringTheRestoreDefersTheUpdate() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (model, concealer) = session(client)
    var recovery = Recovery()
    // Every Accessibility request now fails.
    client.unresponsive = [notes1.pid, terminal.pid]
    var lifecycle = UpdateRelaunch()
    _ = lifecycle.requested()
    let (step, saved) = restore(&lifecycle, model, &concealer, &recovery, client: client)
    #expect(step == .resume && lifecycle.deferral != nil)
    #expect(saved.hidden.map(\.window) == [key(notes1), key(notes2)])
    #expect(saved.spaces[1].windows == [key(notes1), key(notes2)])
  }

  @Test(arguments: [true, false])
  func unmanagedUpdateIgnoresOnlyProvenClosures(access: Bool) throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    let client = FakeClient([notes1: window, terminal: window])
    try store.save(crashedSession([notes1, terminal], screens: [laptop], client: client))
    let before = try Data(contentsOf: store.url)
    let recorded = try store.load()
    func decision(_ alive: Set<WindowID>?, start: Double? = nil) -> UpdateRelaunch.Restoration {
      UpdateRelaunch.unmanaged(
        access: access, held: "invalid config", recorded: recorded, started: { _ in start },
        alive: alive)
    }
    let deferred: UpdateRelaunch.Restoration = access ? .held("invalid config") : .noAccess
    #expect(decision(nil) == deferred)
    #expect(decision([terminal]) == deferred)
    #expect(decision([terminal], start: 1000) == deferred)
    #expect(decision(nil, start: 2000) == .shown)
    var lifecycle = UpdateRelaunch()
    #expect(lifecycle.requested() == .restore)
    #expect(lifecycle.restored(decision([])) == .install)
    #expect(try Data(contentsOf: store.url) == before)
  }

  @Test func accessibilityAlreadyLostDefersOnlyWhileHidesAreRecorded() {
    let client = FakeClient([notes1: window, notes2: window])
    let recorded = crashedSession([notes1, notes2], screens: [laptop], client: client)
    var lifecycle = UpdateRelaunch()
    _ = lifecycle.requested()
    let restoration = UpdateRelaunch.unmanaged(access: false, held: nil, recorded: recorded)
    #expect(restoration == .noAccess)
    #expect(lifecycle.restored(restoration) == .resume)
    #expect(lifecycle.deferral?.contains("Accessibility access") == true)
    // Held with access, or an unreadable record: the update waits too.
    #expect(
      UpdateRelaunch.unmanaged(access: true, held: "config.json is invalid", recorded: recorded)
        == .held("config.json is invalid"))
    #expect(UpdateRelaunch.unmanaged(access: false, held: nil, recorded: nil) == .noAccess)
    // Nothing hidden: nothing to show, so the retry installs.
    var empty = recorded
    empty.hidden = []
    #expect(lifecycle.requested() == .restore)
    #expect(
      lifecycle.restored(UpdateRelaunch.unmanaged(access: false, held: nil, recorded: empty))
        == .install)
  }

  @Test func cancelledUpdateResumesManagementAndInstallsNothing() {
    let client = FakeClient([notes1: window, notes2: window, terminal: window])
    var (model, concealer) = session(client)
    var recovery = Recovery()
    var lifecycle = UpdateRelaunch()
    #expect(lifecycle.requested() == .restore)
    #expect(lifecycle.requested() == .wait)
    // Called off while the windows are being shown.
    #expect(lifecycle.cancelled() == .wait)
    let (step, saved) = restore(&lifecycle, model, &concealer, &recovery, client: client)
    #expect(step == .resume && lifecycle.phase == .idle && lifecycle.deferral == nil)
    let (_, resumed) = resume(saved)
    #expect(resumed.space(resumed.spaceOrder[1])?.windows == [notes1, notes2])

    // Called off after the go-ahead (the installer failed): management resumes.
    _ = lifecycle.requested()
    #expect(lifecycle.restored(.shown) == .install)
    #expect(lifecycle.cancelled() == .resume && lifecycle.phase == .idle)
    // Called off while waiting: the deferral goes; management never stopped for it.
    _ = lifecycle.requested()
    #expect(lifecycle.restored(.noAccess) == .resume)
    #expect(lifecycle.cancelled() == .wait && lifecycle.deferral == nil)
  }

  @Test func userMinimizeAfterParkingDoesNotHoldTheUpdate() {
    let client = FakeClient([notes1: window])
    let state = crashedSession([notes1], screens: [laptop], client: client)
    client.minimized = [notes1]
    var recovery = Recovery(state)
    var model = SpaceModel(names: ["One", "Two"])
    _ = recovery.place(notes1, key: key(notes1), in: &model)
    var concealer = Concealer()
    var lifecycle = UpdateRelaunch()
    _ = lifecycle.requested()
    let (step, saved) = restore(&lifecycle, model, &concealer, &recovery, client: client)
    #expect(step == .install)
    #expect(client.minimized == [notes1] && saved.hidden.isEmpty)
  }
}
