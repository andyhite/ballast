import BallastCore
import CoreGraphics
import Testing

private let a = WindowID(pid: 10, number: 41)
private let b = WindowID(pid: 10, number: 42)
private let home = CGRect(x: 20, y: 30, width: 480, height: 350)
private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
private let screens = [ScreenArea(id: 1, frame: bounds, visible: bounds, primaryHeight: 800)]

private func key(_ id: WindowID) -> WindowKey {
  WindowKey(pid: id.pid, started: 1, number: id.number)
}

@Suite struct NativeTabRecoveryTests {
  /// An earlier session parked 42. This one lists 41 first, so tile 41 must own 42's hide
  /// once the bar proves 42 is 41's tab, whether or not 42 was briefly seen without a bar.
  @Test(arguments: [false, true])
  func tileOwnsEarlierHideUnderNewHostAfterFailedTakeover(late: Bool) throws {
    let physical = ScriptedClient([a: home, b: home])
    var old = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    old.model.adopt(b, floating: true)
    _ = try old.concealer.conceal(b, screens: screens, client: physical).get()
    old.model.focusSpace(old.model.spaceOrder[1])
    var recovery = Recovery(
      RecoveryState(
        model: old.model, shown: old.model.focusedSpace, concealer: old.concealer, key: key))
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    session.model.focusSpace(session.model.spaceOrder[1])

    var routes = NativeTabRouting<String>(pid: 10)
    var owner = a
    let client = RoutedClient(physical) { id in
      routes.target(of: id) { host, _ in host == owner }
    }
    func live(_ k: WindowKey) -> Bool { k.started == 1 && routes.tile(for: k.id) != nil }
    func step(_ host: WindowID, bar: Bool) {
      owner = host
      var next = routes
      let change = next.reconcile(listed: [host], alive: [a, b]) { _ in bar ? "shared" : nil }
      recovery.retarget(
        change.retargeted, from: { routes.recoveryTarget(of: $0).map(key) },
        to: { next.recoveryTarget(of: $0).map(key) })
      routes = next
      var decisions: [WindowID: Adoption] = [:]
      for id in change.delta.added {
        decisions[id] = recovery.listingDecision(for: key(host)) {
          .place(space: nil, floating: false)
        }
      }
      session.apply(change.delta, decisions: decisions, fixed: [], recovery: &recovery) { id in
        routes.recoveryTarget(of: id).map(key)
      }
      if !change.delta.added.isEmpty {
        _ = recovery.retry(
          live: live, now: 0, concealer: &session.concealer, screens: screens, client: client)
      }
    }

    step(a, bar: true)
    if late {
      physical.unreadable.insert(b)
      step(b, bar: false)
      physical.unreadable.remove(b)
    }
    step(b, bar: true)
    #expect(routes.tile(for: b) == a && live(key(b)))

    let held = recovery.revealAll(
      live: live, now: 100, concealer: &session.concealer, unminimizable: { _ in true },
      screens: screens, client: client)
    #expect(held.isEmpty && recovery.leftover.hidden.isEmpty)
    #expect(physical.frames[b] == home)
  }

  @Test(arguments: [false, true], [false, true])
  func parkedHostJoinsAnotherBarBeforeItsSiblingCloses(earlyMiss: Bool, carried: Bool) throws {
    let c = WindowID(pid: a.pid, number: 43)
    let physical = ScriptedClient([a: home, b: home, c: home])
    var routes = NativeTabRouting<String>(pid: a.pid)
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    var recovery = Recovery()
    let client = RoutedClient(physical) { tile in
      routes.target(of: tile) { host, _ in host == b }
    }
    func identity(_ id: WindowID) -> WindowKey? { routes.recoveryTarget(of: id).map(key) }
    func snapshot() -> RecoveryState {
      RecoveryState(
        model: session.model, shown: session.model.focusedSpace, concealer: session.concealer,
        carried: recovery, key: identity)
    }
    func step(_ host: WindowID, _ bar: String, alive: Set<WindowID>) {
      var next = routes
      let change = next.reconcile(listed: [host], alive: alive) { _ in bar }
      recovery.retarget(change.retargeted, from: identity) { next.recoveryTarget(of: $0).map(key) }
      routes = next
      if !change.delta.isEmpty {
        session.apply(
          change.delta, decisions: [c: .place(space: nil, floating: true)], fixed: [],
          recovery: &recovery, key: identity)
      }
    }

    step(a, "X", alive: [a, b])
    step(b, "X", alive: [a, b])
    session.model.focusSpace(session.model.spaceOrder[1])
    _ = try session.concealer.conceal(a, screens: screens, client: client).get()
    if carried {
      recovery = Recovery(snapshot())
      recovery.retarget(a, from: key(a), to: key(b))
      session.concealer = Concealer()
    }
    step(c, "Y", alive: earlyMiss ? [b, c] : [a, b, c])
    step(b, "Y", alive: [b, c])
    #expect(snapshot().hidden.contains { $0.window == key(b) && $0.restore == home })
    #expect((session.model.spaceID(containing: a) == nil) == earlyMiss)
    step(b, "Y", alive: [b, c])
    #expect(session.model.spaceID(containing: a) == nil && routes.tile(for: b) == c)
    #expect(snapshot().hidden.map(\.window) == [key(b)])
    let held = recovery.revealAll(
      live: { $0 == key(b) }, now: 10, concealer: &session.concealer, unminimizable: { _ in true },
      screens: screens, client: client)
    #expect(held.isEmpty && physical.frames[b] == home)
  }

  @Test(arguments: [false, true], [false, true])
  func movingBetweenParkedGroupsKeepsBothHomes(destinationFirst: Bool, sourceTaken: Bool) throws {
    try transfer(destinationFirst: destinationFirst, sourceTaken: sourceTaken, lateHost: false)
  }

  @Test(arguments: [false, true], [false, true])
  func savedHostJoiningDuringTransferKeepsBothHomes(
    destinationFirst: Bool, sourceTaken: Bool
  ) throws {
    try transfer(destinationFirst: destinationFirst, sourceTaken: sourceTaken, lateHost: true)
  }

  private func transfer(destinationFirst: Bool, sourceTaken: Bool, lateHost: Bool) throws {
    let c = WindowID(pid: a.pid, number: 43)
    let d = WindowID(pid: a.pid, number: 44)
    let selected = lateHost ? d : a
    let other = CGRect(x: 640, y: 70, width: 480, height: 350)
    let physical = ScriptedClient([a: home, b: home, c: other, d: home.offsetBy(dx: 100, dy: 50)])
    var prior = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    for tile in lateHost ? [a, c, d] : [a, c] {
      prior.model.adopt(tile)
      _ = try prior.concealer.conceal(tile, screens: screens, client: physical).get()
    }
    prior.model.focusSpace(prior.model.spaceOrder[1])
    var recovery = Recovery(
      RecoveryState(
        model: prior.model, shown: prior.model.focusedSpace, concealer: prior.concealer, key: key))
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    let work = session.model.spaceOrder[0]
    session.model.focusSpace(session.model.spaceOrder[1])
    var routes = NativeTabRouting<String>(pid: a.pid)
    let client = RoutedClient(physical) { tile in routes.target(of: tile) { _, _ in true } }
    func identity(_ tile: WindowID) -> WindowKey? { routes.recoveryTarget(of: tile).map(key) }
    func step(_ x: WindowID, _ y: WindowID) {
      var next = routes
      let change = next.reconcile(listed: [x, y], alive: [a, b, c, d]) { $0 == x ? "X" : "Y" }
      let order = change.retargeted.sorted {
        destinationFirst ? $0.number > $1.number : $0.number < $1.number
      }
      recovery.retarget(order, from: identity) { next.recoveryTarget(of: $0).map(key) }
      routes = next
      session.apply(change.delta, decisions: [:], fixed: [], recovery: &recovery, key: identity)
    }

    step(a, c)
    session.model.focus(c)
    session.model.focusSpace(session.model.spaceOrder[1])
    physical.unreadable = sourceTaken ? [c] : [a, c]
    _ = recovery.retry(
      live: { routes.tile(for: $0.id) != nil }, now: 0, concealer: &session.concealer,
      screens: screens, client: client)
    physical.unreadable = []
    physical.frames[b] = physical.frames[a]
    step(b, c)
    physical.frames[b] = physical.frames[c]
    step(selected, b)

    #expect(session.model.space(work)?.windows == [a, c])
    #expect(session.model.space(work)?.lastFocus == c)
    #expect(session.model.focusedSpace == session.model.spaceOrder[1])
    #expect(routes.tile(for: selected) == a && routes.tile(for: b) == c)
    let snapshot = RecoveryState(
      model: session.model, shown: session.model.focusedSpace, concealer: session.concealer,
      carried: recovery, key: identity)
    #expect(snapshot.spaces.first?.windows == [key(selected), key(b)])
    #expect(snapshot.hidden.map(\.window) == [key(selected), key(b)])
    #expect(snapshot.hidden.map(\.restore) == [home, other])
    let early = recovery.retry(
      live: { _ in true }, now: 2, concealer: &session.concealer, screens: screens, client: client)
    #expect(early.isEmpty)
    let held = recovery.revealAll(
      live: { routes.tile(for: $0.id) != nil }, now: 10, concealer: &session.concealer,
      unminimizable: { _ in true }, screens: screens, client: client)
    #expect(held.isEmpty && recovery.leftover.hidden.isEmpty)
    #expect(physical.frames[selected] == home && physical.frames[b] == other)
  }

  @Test func simultaneousSwapKeepsTheRestoreFrameWithItsTile() {
    var state = RecoveryState()
    state.hidden = [
      RecoveryRecord(window: key(a), restore: home),
      RecoveryRecord(window: key(b), restore: bounds),
    ]
    var recovery = Recovery(state)
    recovery.retarget([a, b], from: key) { key($0 == a ? b : a) }
    #expect(recovery.pending(live: { $0 == key(b) }) == [a])
    #expect(recovery.pending(live: { $0 == key(a) }) == [b])
    let swapped = [
      RecoveryRecord(window: key(b), restore: home),
      RecoveryRecord(window: key(a), restore: bounds),
    ]
    #expect(recovery.leftover.hidden == swapped)
  }

  @Test func replacingTheLastHostClearsTheOldTilesPendingRestore() {
    var routes = NativeTabRouting<String>(pid: a.pid)
    var session = SpaceSession(model: SpaceModel(names: ["Work"]))
    var setup = Recovery()
    session.apply(
      routes.reconcile(listed: [a], alive: [a]) { _ in "bar" }.delta, decisions: [:], fixed: [],
      recovery: &setup, key: { _ in nil })
    var saved = RecoveryState()
    saved.hidden = [RecoveryRecord(window: key(a), restore: home)]
    var recovery = Recovery(saved)
    let switched = routes.reconcile(listed: [b], alive: [b], afterPause: true) { _ in "bar" }
    recovery.retarget(a, from: key(a), to: key(b))
    #expect(switched.delta.added.isEmpty && switched.delta.removed.isEmpty)
    #expect(!switched.delta.listingChanged)
    #expect(recovery.pending(live: { $0 == key(b) }) == [a])

    let replacement = routes.reconcile(listed: [b], alive: [b], replaced: [b]) { _ in nil }
    session.apply(replacement.delta, decisions: [:], fixed: [], recovery: &recovery) {
      routes.recoveryTarget(of: $0).map(key)
    }
    #expect(session.model.spaceID(containing: a) != nil)
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test func pendingGroupSurvivesAnIncompletePauseListingButNotClosureOrPIDReuse() {
    let record = RecoveryRecord(window: key(a), restore: home)
    var state = RecoveryState()
    state.hidden = [record]
    var recovery = Recovery(state)
    // WindowServer missed the host and AX did not answer.
    _ = recovery.pruneForPause(started: { _ in 1 }, alive: [], tabHost: { _, old in old })
    #expect(recovery.leftover.hidden == [record])

    var reused = recovery
    _ = reused.pruneForPause(started: { _ in 2 }, alive: [a], tabHost: { _, old in old })
    #expect(reused.leftover.hidden.isEmpty)
    _ = recovery.pruneForPause(started: { _ in 1 }, alive: [], tabHost: { _, _ in nil })
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test func retargetKeepsOneRecordWhenNewKeyAlreadyHasOne() {
    let first = RecoveryRecord(window: key(a), restore: home)
    let second = RecoveryRecord(window: key(b), restore: bounds)
    var state = RecoveryState()
    state.hidden = [first, second]
    var recovery = Recovery(state)
    recovery.retarget(a, from: key(a), to: key(b))
    #expect(recovery.leftover.hidden == [first, second])
  }
}
