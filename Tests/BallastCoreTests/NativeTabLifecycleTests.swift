import BallastCore
import Testing

private let a = WindowID(pid: 10, number: 41)
private let b = WindowID(pid: 10, number: 42)
private let n = WindowID(pid: 10, number: 43)  // neighbor
private let d = WindowID(pid: 10, number: 44)  // same-title, unrelated
private let o = WindowID(pid: 10, number: 45)  // focused on the other Space
private let everyone: Set<WindowID> = [a, b, n, d, o]

private let one = DisplayDescriptor(
  id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1200, height: 800))
private let two = DisplayDescriptor(
  id: 2, isBuiltIn: false, frame: DisplayFrame(x: 1200, y: 0, width: 1200, height: 800))

/// Work holds [a, n, d] where `a` owns bar "X"; `o` lives on Other. Focus sits on `a`
/// (the source) or on `o` (a different Space).
private struct Lab {
  var routes = NativeTabRouting<String>(pid: 10)
  var session = SpaceSession(model: SpaceModel(names: ["Work", "Other"]))
  var recovery = Recovery()
  let viaSession: Bool
  var model: SpaceModel { session.model }
  var work: SpaceID { model.spaceOrder[0] }
  var other: SpaceID { model.spaceOrder[1] }

  init(focusSource: Bool, viaSession: Bool = false) {
    self.viaSession = viaSession
    pass([a, n, d], bars: [a: "X"])
    routes.updateTitle("Notes", of: a)
    routes.updateTitle("Notes", of: d)
    session.model.adopt(o, into: other)
    session.model.focus(focusSource ? a : o)
  }

  func windows(_ space: SpaceID) -> [WindowID] { model.space(space)?.windows ?? [] }

  @discardableResult
  mutating func pass(
    _ listed: [WindowID]?, alive: Set<WindowID> = everyone, bars: [WindowID: String] = [:],
    replaced: Set<WindowID> = []
  ) -> WindowDelta {
    let change = routes.reconcile(listed: listed, alive: alive, replaced: replaced) { bars[$0] }
    let delta = change.delta
    if viaSession {
      let decisions = Dictionary(
        uniqueKeysWithValues: delta.added.map { ($0, Adoption.place(space: nil, floating: false)) })
      session.apply(delta, decisions: decisions, fixed: [], recovery: &recovery, key: { _ in nil })
    } else {
      session.model.apply(delta)
    }
    return delta
  }

  /// `b` is listed standalone first, then proven to share `a`'s bar.
  mutating func join() {
    pass([b, n, d])
    pass([b, n, d], bars: [b: "X"])
  }

  mutating func displays(_ list: [DisplayDescriptor]) {
    let current = session.model
    session.setup.displaysChanged(list, model: current, saved: [:])
  }

  func targets() -> [WindowID?] { [a, n, d].map { routes.name(of: $0)?.target } }
}

@Suite struct NativeTabLifecycleTests {
  @Test func resizedTileAndBarItemSurviveDetachingAndRejoiningTheOriginalHost() throws {
    var lab = Lab(focusSource: true, viaSession: true)
    lab.displays([one])
    let key = LayoutKey(space: lab.work, screen: one.id)
    var input = LayoutInput(
      bounds: .init(x: 0, y: 0, width: 1200, height: 800), windows: lab.windows(lab.work))
    var state = SpaceLayoutState(layout: .stack)
    let resized = state.resize(a, axis: .columns, by: 60, in: &input)
    #expect(resized)
    lab.session.layoutStates[key] = state

    func tiles() throws -> [WindowFrame] {
      let space = try #require(lab.model.space(lab.work))
      let screen = try #require(lab.session.setup.current?.display(of: lab.work))
      let saved = try #require(lab.session.layoutStates[LayoutKey(space: space.id, screen: screen)])
      let current = LayoutInput(bounds: input.bounds, windows: space.windows)
      return LayoutPass(space: space, screen: screen, layout: .stack, state: saved, input: current)
        .placed
    }

    func checkBar(_ labels: [String], hosts: [WindowID]) {
      let rows = lab.windows(lab.work).map { id in
        WindowSummary(
          id: id, app: "Editor", title: lab.routes.title(of: id), name: lab.routes.name(of: id),
          space: lab.work, active: lab.model.focusTarget == id)
      }
      #expect(AppBar.labels(rows) == labels)
      #expect(rows.compactMap { $0.name?.target } == hosts)
      #expect(rows.filter(\.active).map(\.id) == [a])
      #expect(lab.windows(lab.other) == [o])
    }

    let original = try tiles()
    #expect(original.map(\.window) == [a, n, d])
    checkBar(["Notes", "Editor", "Notes (2)"], hosts: [a, n, d])
    lab.pass([n, b, d], bars: [b: "X"])
    lab.routes.updateTitle("Draft", of: b)
    checkBar(["Draft", "Editor", "Notes"], hosts: [b, n, d])
    #expect(try tiles() == original)

    // The detached host's physical number is still the group's logical tile ID.
    lab.displays([two])
    let split = lab.pass([d, b, a, n], bars: [b: "X"])
    let detached = try #require(split.added.first)
    lab.routes.updateTitle("Notes", of: a)
    #expect(lab.windows(lab.work) == [a, detached, n, d])
    checkBar(["Draft", "Notes", "Editor", "Notes (2)"], hosts: [b, a, n, d])
    lab.pass([a, n, d])
    #expect(lab.windows(lab.work) == [a, detached, n, d])

    lab.pass([a, n, d], bars: [a: "X"])
    lab.routes.updateTitle("Notes", of: a)
    lab.displays([one])
    checkBar(["Notes", "Editor", "Notes (2)"], hosts: [a, n, d])
    #expect(lab.routes.name(of: detached) == nil)
    #expect(try tiles() == original)
  }

  @Test(arguments: [true, false], [true, false])
  func standaloneWindowMergesAfterSharedBarProofAndKeepsTheSameTitleWindow(
    focusSource: Bool, viaSession: Bool
  ) {
    var lab = Lab(focusSource: focusSource, viaSession: viaSession)
    let space = lab.model.focusedSpace
    let focus = lab.model.focusTarget
    let independent = lab.pass([b, n, d])
    #expect(independent.added == [b] && lab.model.spaceID(containing: b) == space)
    let proof = lab.pass([b, n, d], bars: [b: "X"])
    #expect(proof.removed == [b] && proof.added.isEmpty)
    let repeatProof = lab.pass([b, n, d], bars: [b: "X"])
    #expect(repeatProof.isEmpty)
    #expect(lab.windows(lab.work) == [a, n, d] && lab.windows(lab.other) == [o])
    #expect(lab.model.focusedSpace == space && lab.model.focusTarget == focus)
    #expect(lab.routes.tile(for: b) == a && lab.routes.tile(for: a) == nil)
    #expect(lab.routes.tile(for: d) == d && lab.routes.title(of: d) == "Notes")
    #expect(lab.targets() == [b, n, d])
  }

  @Test(arguments: [true, false])
  func mergingTheFocusedWindowKeepsFocusOnItsHost(viaSession: Bool) {
    var lab = Lab(focusSource: true, viaSession: viaSession)
    lab.pass([a, b, n, d], bars: [a: "X"])
    lab.session.model.focus(n)
    lab.session.model.focus(b)
    lab.pass([b, n, d], bars: [b: "X"])
    #expect(lab.model.focusTarget == a && lab.targets() == [b, n, d])
  }

  @Test(arguments: [true, false], [true, false])
  func detachingWhileTheOriginalBarSurvivesInsertsAfterItsTile(
    focusSource: Bool, newBar: Bool
  ) {
    var lab = Lab(focusSource: focusSource)
    lab.join()
    let space = lab.model.focusedSpace
    let focus = lab.model.focusTarget
    let bars = newBar ? [a: "X", b: "Y"] : [a: "X"]
    let split = lab.pass([b, a, b, n, d], bars: bars)
    let repeated = lab.pass([a, b, n, d], bars: bars)
    #expect(split.added == [b] && repeated.isEmpty)
    #expect(lab.windows(lab.work) == [a, b, n, d] && lab.windows(lab.other) == [o])
    #expect(lab.model.focusedSpace == space && lab.model.focusTarget == focus)
    #expect(lab.routes.tile(for: a) == a && lab.routes.tile(for: b) == b)
    #expect(lab.targets() == [a, n, d])
  }

  @Test(arguments: [a, b], [true, false])
  func detachingWithoutAnyBarLeavesTheTileWithTheLastSelectedHost(
    selected: WindowID, focusSource: Bool
  ) throws {
    var lab = Lab(focusSource: focusSource)
    lab.join()
    lab.pass([selected, n, d], bars: [selected: "X"])
    let space = lab.model.focusedSpace
    let focus = lab.model.focusTarget
    let split = lab.pass([a, b, n, d])
    let fresh = try #require(split.added.first)
    let leaver = selected == a ? b : a
    #expect(split.added.count == 1 && fresh != a)
    let repeated = lab.pass([a, b, n, d])
    #expect(repeated.isEmpty)
    #expect(lab.routes.tile(for: selected) == a && lab.routes.tile(for: leaver) == fresh)
    #expect(lab.routes.name(of: a)?.target == selected)
    #expect(lab.routes.name(of: fresh)?.target == leaver)
    #expect(lab.windows(lab.work) == [a, fresh, n, d] && lab.windows(lab.other) == [o])
    #expect(lab.model.focusedSpace == space && lab.model.focusTarget == focus)
  }

  @Test func partialBarlessListingDoesNotChangeTheSelectedHostOnDetach() throws {
    var lab = Lab(focusSource: true, viaSession: true)
    lab.join()
    let gap = lab.pass([a, n, d])
    #expect(gap.isEmpty && lab.routes.name(of: a)?.target == nil)
    #expect(lab.routes.recoveryTarget(of: a) == a)

    let split = lab.pass([a, b, n, d])
    let detached = try #require(split.added.first)
    #expect(lab.windows(lab.work) == [a, detached, n, d])
    #expect(lab.model.focusTarget == a && lab.routes.tile(for: b) == a)
    #expect(lab.routes.tile(for: a) == detached)
  }

  @Test func monitorChangesBetweenProofAndDetachKeepEveryTile() {
    var lab = Lab(focusSource: false, viaSession: true)
    lab.displays([one])
    lab.pass([b, n, d])
    lab.displays([one, two])
    lab.pass([b, n, d], bars: [b: "X"])
    lab.displays([one])
    #expect(lab.windows(lab.work) == [a, n, d] && lab.windows(lab.other) == [o])
    #expect(lab.model.focusTarget == o)
    let split = lab.pass([a, b, n, d], bars: [a: "X"])
    #expect(split.added == [b])
    lab.displays([one, two])
    let repeated = lab.pass([a, b, n, d], bars: [a: "X"])
    #expect(repeated.isEmpty)
    #expect(lab.windows(lab.other) == [o] && lab.windows(lab.work) == [a, b, n, d])
    #expect(lab.model.focusTarget == o)
  }

  @Test(arguments: ["space", "float", "ignore", "saved", "fixed"])
  func detachHonorsRulesSavedPlacementAndFixedSizes(policy: String) throws {
    var lab = Lab(focusSource: false, viaSession: true)
    lab.join()
    let split = lab.routes.reconcile(listed: [a, b, n, d], alive: everyone) { $0 == a ? "X" : nil }
    let id = try #require(split.delta.added.first)
    let key = WindowKey(pid: b.pid, started: 10, number: b.number)
    var config = Configuration.defaults
    config.appRules = [
      .init(bundleID: "space", space: lab.other.rawValue, policy: .tile),
      .init(bundleID: "float", policy: .float),
      .init(bundleID: "ignore", policy: .ignore),
      .init(bundleID: "saved", space: lab.work.rawValue, policy: .tile),
    ]
    if policy == "saved" {
      var saved = RecoveryState()
      saved.spaces = [.init(id: lab.other.rawValue, windows: [key], floating: [key])]
      lab.recovery = Recovery(saved)
    }
    let decision = config.adoption(
      of: policy, resizable: policy != "fixed", ruleDefaultSpace: lab.model.focusedSpace)
    lab.session.apply(
      split.delta, decisions: [id: decision], fixed: policy == "fixed" ? [id] : [],
      recovery: &lab.recovery, key: { _ in key })
    #expect(lab.model.focusTarget == o && lab.model.focusedSpace == lab.other)
    if policy == "ignore" {
      #expect(lab.model.isAttached(id) && lab.model.spaceID(containing: id) == lab.other)
    } else if policy == "fixed" {
      #expect(lab.windows(lab.work) == [a, id, n, d])
      #expect(lab.model.space(lab.work)?.floating == [id])
    } else {
      #expect(lab.windows(lab.other) == (policy == "saved" ? [id, o] : [o, id]))
      #expect(lab.model.space(lab.other)?.floating.contains(id) == (policy != "space"))
    }
  }

  @Test func simultaneousBarClaimsSuspendAnEstablishedGroupWithoutSplittingIt() {
    var lab = Lab(focusSource: true)
    lab.join()
    let before = lab.model
    let ambiguous = lab.pass([a, b, n, d], bars: [a: "X", b: "X"])
    #expect(ambiguous.added.isEmpty && ambiguous.removed.isEmpty)
    #expect(lab.routes.name(of: a)?.target == nil && lab.routes.recoveryTarget(of: a) == b)
    lab.pass([a, n, d], bars: [a: "X"])
    #expect(lab.model == before && lab.targets() == [a, n, d])
  }

  @Test func theFirstKnownHostCanDetachAsAnotherTabFirstShowsTheBar() throws {
    var lab = Lab(focusSource: false)
    let split = lab.pass([a, b, n, d], bars: [b: "X"])
    let fresh = try #require(split.added.first)
    #expect(lab.routes.tile(for: a) == fresh && lab.routes.tile(for: b) == a)
    #expect(lab.windows(lab.work) == [a, fresh, n, d] && lab.model.focusTarget == o)
  }

  @Test(arguments: [nil, [WindowID]()] as [[WindowID]?])
  func listingGapsNeitherMergeNorCloseAndTheBarResumesTheTile(gap: [WindowID]?) {
    var lab = Lab(focusSource: true)
    lab.join()
    let before = lab.model
    for _ in 0..<(WindowTracker.closureMisses + 2) {
      let change = lab.pass(gap)
      #expect(change.added.isEmpty && change.removed.isEmpty)
    }
    #expect(lab.model == before)
    #expect(lab.routes.recoveryTarget(of: a) == b)
    let back = lab.pass([b, n, d], bars: [b: "X"])
    #expect(back.added.isEmpty && back.removed.isEmpty)
    #expect(lab.model == before && lab.routes.tile(for: b) == a && lab.targets() == [b, n, d])
  }

  @Test func confirmedClosureRetiresTheTileOnceAndOnlyAfterEveryHostIsGone() {
    var lab = Lab(focusSource: true)
    lab.join()
    let rest: Set<WindowID> = [n, d, o]
    var removed: [WindowID] = []
    let firstMiss = lab.pass([n, d], alive: rest)
    #expect(firstMiss.removed.isEmpty && lab.model.focusTarget == a)
    for _ in 1..<(WindowTracker.closureMisses + 3) {
      removed += lab.pass([n, d], alive: rest).removed
    }
    #expect(removed == [a])
    #expect(lab.windows(lab.work) == [n, d] && lab.windows(lab.other) == [o])
    #expect(lab.routes.tile(for: b) == nil && lab.routes.tile(for: d) == d)
  }

  @Test func aClosedTabDoesNotRetireTheTileWhileAnotherHostLives() {
    var lab = Lab(focusSource: true)
    lab.join()
    let before = lab.model
    for _ in 0..<(WindowTracker.closureMisses + 3) {
      let change = lab.pass([b, n, d], alive: [b, n, d, o], bars: [b: "X"])
      #expect(change.added.isEmpty && change.removed.isEmpty)
    }
    #expect(lab.model == before && lab.routes.tile(for: b) == a)
  }

  @Test func nativeTabSwitchKeepsAStackGroupWithASameAppWindowUntilConfirmedClosure() {
    var lab = Lab(focusSource: true, viaSession: true)
    lab.session.model.group(n, with: a)
    func group() -> (members: [WindowID], active: WindowID)? {
      lab.model.space(lab.work)?.stackGroups.first.map { ($0.members, $0.active) }
    }
    #expect(lab.model.space(lab.work)?.stackGroups.count == 1)
    #expect(group()?.members == [a, n] && group()?.active == n)
    lab.session.model.focus(a)
    #expect(group()?.active == a)

    // Native switch to host b: the tile stays `a`, the group, order and selection are untouched.
    lab.join()
    #expect(lab.routes.tile(for: b) == a)
    #expect(lab.windows(lab.work) == [a, n, d] && group()?.members == [a, n])
    #expect(group()?.active == a && lab.model.focusTarget == a)

    // Transient missing listings neither close, merge nor change the group.
    let before = lab.model
    for _ in 0..<(WindowTracker.closureMisses + 2) {
      let change = lab.pass(nil)
      #expect(change.added.isEmpty && change.removed.isEmpty)
    }
    #expect(lab.model == before)

    // Native detach, then rejoin: the detached tab is its own tile and may not join the group twice.
    let split = lab.pass([d, b, a, n], bars: [b: "X"])
    let detached = split.added.first
    #expect(detached != nil)
    lab.pass([b, n, d], bars: [b: "X"])
    let all = lab.windows(lab.work)
    #expect(Set(all).count == all.count && all.filter { $0 == a }.count == 1)
    #expect(group()?.members.filter { $0 == a }.count == 1)

    // Confirmed closure of every host of `a` removes it; the lone `n` dissolves the group.
    let rest: Set<WindowID> = [n, d, o]
    for _ in 0..<(WindowTracker.closureMisses + 3) { lab.pass([n, d], alive: rest) }
    #expect(lab.windows(lab.work) == [n, d])
    #expect(lab.model.space(lab.work)?.stackGroups.isEmpty == true)
  }

  @Test func aReplacedStandaloneElementKeepsItsSlotAndAReusedClosedNumberGetsANewTile() throws {
    var lab = Lab(focusSource: false, viaSession: true)
    let swapped = lab.pass([a, n, d], bars: [a: "X"], replaced: [d])
    #expect(swapped.replaced == [d] && swapped.added.isEmpty && swapped.removed.isEmpty)
    #expect(lab.windows(lab.work) == [a, n, d] && lab.routes.tile(for: d) == d)
    #expect(lab.model.focusTarget == o)

    lab.join()
    for _ in 0..<(WindowTracker.closureMisses + 2) {
      lab.pass([b, n, d], alive: [b, n, d, o], bars: [b: "X"])
    }
    let reused = lab.pass([a, b, n, d], bars: [b: "X"])
    let fresh = try #require(reused.added.first)
    #expect(reused.added.count == 1 && fresh != a)
    #expect(lab.routes.tile(for: b) == a && lab.routes.tile(for: a) == fresh)
    #expect(lab.windows(lab.work) == [a, n, d] && lab.windows(lab.other) == [o, fresh])
    #expect(lab.model.focusTarget == o)
  }
}
