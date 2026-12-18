import BallastCore
import CoreGraphics
import Foundation
import Testing

private let a = WindowID(pid: 10, number: 41)
private let b = WindowID(pid: 10, number: 42)
private let c = WindowID(pid: 10, number: 43)
private let other = WindowID(pid: 10, number: 44)
private let home = CGRect(x: 20, y: 30, width: 480, height: 350)
private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
private let screen = ScreenArea(id: 1, frame: bounds, visible: bounds, primaryHeight: 800)

private func key(_ id: WindowID) -> WindowKey {
  WindowKey(pid: id.pid, started: 1, number: id.number)
}

private final class TabDesktop: SpaceDesktop {
  var routes = NativeTabRouting<String>(pid: a.pid)
  let physical = ScriptedClient([a: home, b: home, c: home, other: home])
  var owner: WindowID? = a
  var listedWithoutBar: WindowID?
  let screens = [screen]
  let carried = Recovery()
  var applier = FrameApplier()
  var saved = RecoveryState()
  var savedKeys: [WindowID: WindowKey] = [:]
  var missingKeys: [WindowID] = []
  func missingRecoveryKey(_ window: WindowID) { missingKeys.append(window) }
  var raised: [WindowID] = []
  var released: [WindowID] = []
  var client: RoutedClient<ScriptedClient> { RoutedClient(physical, target: target) }

  func target(_ id: WindowID) -> WindowID? {
    routes.target(of: id) { host, bar in
      bar == "bar" && host == (self.owner ?? self.listedWithoutBar)
    }
  }

  func key(_ window: WindowID) -> WindowKey? {
    routes.recoveryTarget(of: window).map { WindowKey(pid: $0.pid, started: 1, number: $0.number) }
  }

  func canRecordHide(_ window: WindowID) -> Bool { key(window) != nil }
  func desktopPlacement(_ window: WindowID) -> Result<Bool, FrameError> {
    .success(target(window) != nil)
  }
  func isAppHidden(_ pid: Int32) -> Bool { false }
  func destination(of window: WindowID) -> CGRect? { nil }
  func persist(_ state: RecoveryState) -> Bool {
    saved = state
    return true
  }
  func willMove(
    hiding outgoing: [WindowID], showing incoming: [WindowID], from before: [WindowFrame],
    to after: [WindowFrame]
  ) -> Bool { true }
  func moveFailed() {}
  func releaseFocus(from parked: [WindowID]) -> WindowID? {
    released += parked.compactMap(target)
    return nil
  }
  @discardableResult
  func activate(_ window: WindowID) -> Bool {
    guard let host = target(window) else { return false }
    raised.append(host)
    return true
  }

  @discardableResult
  func select(_ host: WindowID, alive: Set<WindowID>? = nil) -> WindowDelta {
    owner = host
    let change = routes.reconcile(listed: [host, host], alive: alive) { _ in "bar" }
    routes.updateTitle("Document \(host.number)", of: host)
    return change.delta
  }
}

extension SpaceSession {
  fileprivate mutating func apply(_ delta: WindowDelta, desk: TabDesktop) {
    var recovery = Recovery()
    apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
  }
}

@Suite struct NativeTabRoutingTests {
  @Test func firstTabKeepsItsVisibleSlotDespiteASpaceRule() {
    let desk = TabDesktop()
    var session = makeSession()
    var recovery = Recovery()
    let initial = desk.routes.reconcile(listed: [a], alive: [a]) { _ in nil }
    session.apply(initial.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    session.model.adopt(c)
    session.model.adopt(other)
    let rule = Adoption.place(space: session.model.spaces[1].id, floating: false)
    let opened = desk.routes.reconcile(listed: [b], alive: [a, b]) { _ in "bar" }
    session.apply(opened.delta, decisions: [b: rule], fixed: [], recovery: &recovery, key: desk.key)
    #expect(session.model.spaces.map(\.windows) == [[a, b, c, other], []])
    #expect(desk.routes.tile(for: a) == nil)
    #expect(!desk.routes.isGrouped(a))

    let returned = desk.select(a, alive: [a, b])
    session.apply(returned, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(session.model.spaces.map(\.windows) == [[b, c, other], []])
    #expect(desk.routes.tile(for: a) == b)
  }

  @Test func closingTheFirstSiblingRestoresTheBarlessSourceAfterTheTimeout() throws {
    let desk = TabDesktop()
    var session = makeSession()
    var recovery = Recovery()
    let rule = Adoption.place(space: session.model.spaces[1].id, floating: false)
    func poll(_ time: Double, _ listed: [WindowID], alive: Set<WindowID>) {
      let change = desk.routes.reconcile(
        listed: listed, alive: alive, now: time, orderedOut: { $0 == a },
        bar: { $0 == b ? "bar" : nil })
      session.apply(
        change.delta, decisions: time == 0 ? [:] : [a: rule, b: rule], fixed: [],
        recovery: &recovery, key: desk.key)
    }
    poll(0, [a, c], alive: [a, c])
    let name = try #require(desk.routes.name(of: a))
    let renamed = desk.routes.rename(name, to: "Research")
    #expect(renamed)
    let original = desk.routes.name(of: a)
    let limit = WindowTracker.unlistedTimeout
    poll(1, [b, c], alive: [a, b, c])
    poll(1 + limit, [b, c], alive: [a, b, c])
    #expect(session.model.spaces.map(\.windows) == [[a, b, c], []])
    #expect(!desk.routes.isGrouped(a) && desk.routes.tile(for: a) == nil)
    poll(2 + limit, [a, c], alive: [a, c])
    poll(3 + limit, [a, c], alive: [a, c])
    #expect(desk.routes.name(of: a) == original)
    #expect(session.model.spaces.map(\.windows) == [[a, c], []])
  }

  @Test func firstTabProtectionEndsOnRelistingOrBarRelease() {
    for relisted in [false, true] {
      var routes = NativeTabRouting<String>(pid: a.pid)
      let limit = WindowTracker.unlistedTimeout
      func poll(_ time: Double, _ listed: [WindowID], bar: Bool) -> [WindowID] {
        routes.reconcile(
          listed: listed, alive: [a, b], now: time, orderedOut: { $0 == a },
          confirmedBarless: { _ in !bar }, bar: { $0 == b && bar ? "bar" : nil }
        ).closed
      }
      _ = poll(0, [a], bar: false)
      _ = poll(1, [b], bar: true)
      _ = poll(2, relisted ? [a, b] : [b], bar: relisted)
      #expect(poll(3, [b], bar: relisted).isEmpty)
      #expect(poll(3 + limit, [b], bar: relisted) == [a])
    }
  }

  @Test(arguments: [[], [a, c]])
  func newBarNeedsExactlyOneMissingStandalone(_ missing: [WindowID]) {
    let desk = TabDesktop()
    var session = makeSession()
    var recovery = Recovery()
    let initial = desk.routes.reconcile(listed: missing, alive: Set(missing)) { _ in nil }
    session.apply(initial.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    let opened = desk.routes.reconcile(listed: [b], alive: Set(missing + [b])) { _ in "bar" }
    let rule = Adoption.place(space: session.model.spaces[1].id, floating: false)
    session.apply(opened.delta, decisions: [b: rule], fixed: [], recovery: &recovery, key: desk.key)
    #expect(session.model.spaces.map(\.windows) == [missing, [b]])
    #expect(opened.delta.detached.isEmpty)
  }

  @Test func releasedTileSurvivesThenTakesTheFirstTabPathInPlace() throws {
    let desk = TabDesktop()
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    var recovery = Recovery()
    let work = session.model.focusedSpace
    let first = WindowID(pid: a.pid, number: 40)
    desk.select(a)
    desk.select(b, alive: [a, b])
    for _ in 0..<WindowTracker.closureMisses { desk.select(b, alive: [b]) }
    #expect(desk.routes.tile(for: b) == a && desk.routes.recoveryTarget(of: a) == b)
    session.model.adopt(first)
    session.model.adopt(a, floating: true)
    session.model.adopt(other)
    session.model.focus(a)
    let original = try #require(desk.routes.name(of: a))
    let renamed = desk.routes.rename(original, to: "Research")
    #expect(renamed)
    _ = try session.concealer.conceal(a, screens: desk.screens, client: desk.client).get()
    session.model.focusSpace(session.model.spaceOrder[1])
    #expect(session.save(to: desk))
    let record = desk.saved.hidden
    #expect(record.map(\.window) == [key(b)] && record.first?.restore == home)

    // The group is released: the survivor b has no bar, and the tile keeps its identity.
    desk.owner = nil
    desk.listedWithoutBar = b
    let released = desk.routes.reconcile(
      listed: [b], alive: [b], confirmedBarless: { $0 == b }, bar: { _ in nil })
    session.apply(released.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(released.delta.isEmpty)
    #expect(!desk.routes.isGrouped(a) && desk.routes.tile(for: b) == a)
    #expect(desk.routes.name(of: a)?.nickname == "Research")
    #expect(session.model.spaces[0].id == work)
    #expect(session.model.spaces.map(\.windows) == [[first, a, other], []])
    #expect(session.save(to: desk) && desk.saved.hidden == record)

    // A new tab joins b: the first-tab path keeps the slot and ignores the app's Space rule.
    desk.listedWithoutBar = nil
    desk.owner = c
    let rule = Adoption.place(space: session.model.spaces[1].id, floating: false)
    let opened = desk.routes.reconcile(listed: [c], alive: [b, c]) { _ in "bar" }
    #expect(opened.delta.detached[c] == a)
    session.apply(opened.delta, decisions: [c: rule], fixed: [], recovery: &recovery, key: desk.key)
    #expect(session.model.spaces.map(\.windows) == [[first, a, c, other], []])

    // Selecting the original tab merges into the new tile, leaving one tile in that position.
    let returned = desk.select(b, alive: [b, c])
    session.apply(returned, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(session.model.spaces.map(\.windows) == [[first, c, other], []])
    #expect(desk.routes.tile(for: b) == c && desk.routes.name(of: a) == nil)
  }

  @Test func focusFollowsTheSelectedHostOnlyWhileItStillOwnsTheBar() {
    let desk = TabDesktop()
    desk.select(a)
    desk.select(b)
    let focused = NativeTabRouting.focusedWindow(b, in: [desk.routes], verifiedTarget: desk.target)
    #expect(focused == a)
    desk.owner = c
    let stale = NativeTabRouting.focusedWindow(b, in: [desk.routes], verifiedTarget: desk.target)
    #expect(stale == nil)
  }

  @Test func optionalSessionPropertiesBelongToTheLogicalTile() throws {
    let desk = TabDesktop()
    var session = makeSession()
    let space = session.model.focusedSpace
    desk.select(a)
    desk.owner = b
    _ = desk.routes.reconcile(listed: [b, other], alive: [a, b, other]) { $0 == b ? "bar" : nil }
    try #require(desk.routes.tile(for: b) == a)
    let app = Data(repeating: 1, count: 32)
    let group = UUID()
    let arrivals = [a, other].map { id in
      session.model.adopt(id)
      return SessionMatcher.Arrival(
        key: key(id),
        identity: .init(app: app, document: Data(repeating: UInt8(id.number), count: 32)),
        placement: .ordinary(.place(space: space, floating: false)))
    }
    let hints = arrivals.enumerated().map { rank, arrival in
      SessionHint(
        id: UUID(), identity: arrival.identity, space: space, floating: false,
        lastSeen: Date(timeIntervalSince1970: 0), nickname: rank == 0 ? "Research" : nil,
        group: .init(id: group, rank: rank, selected: rank == 1), width: rank == 0 ? 0.4 : nil)
    }
    var restoration = SessionRestoration(hints: hints)
    let result = restoration.restore(
      arrivals, completeApps: [app], now: Date(timeIntervalSince1970: 2), session: &session,
      desktop: desk,
      rename: { id, label in
        if let name = desk.routes.name(of: id) { _ = desk.routes.rename(name, to: label) }
      })
    _ = try #require(result).get()
    #expect(session.model.space(space)?.stackGroups.first?.members == [a, other])
    #expect(desk.routes.name(of: a)?.nickname == "Research")
    #expect(session.anchors[a]?.width == 0.4)
    #expect(session.anchors[b] == nil)
    #expect(desk.physical.moved == [b])
    #expect(desk.raised.isEmpty)
  }

  private func makeSession() -> SpaceSession {
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    session.setup.displaysChanged(
      [
        DisplayDescriptor(
          id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1200, height: 800))
      ],
      model: session.model, saved: [:])
    return session
  }

  enum Arrival: CaseIterable {
    case neverListed, listCatchesUp, listedBeforeLeaving, listedWhileParked, delayedVisibility
    case listedWithoutEvent
    case delayedSubrole, subroleGapBeforeLeaving, subroleGapWhileParked
    case delayedNumber, numberGapBeforeLeaving, numberGapWhileParked, incompleteCreation
  }

  @Test(arguments: Arrival.allCases)
  func directWindowBeforeListingFollowsItsSpace(arrival: Arrival) throws {
    let desk = TabDesktop()
    var session = makeSession()
    let work = session.model.focusedSpace
    let away = session.model.spaceOrder[1]
    var config = Configuration.defaults
    config.setRule(
      .init(
        bundleID: "editor", policy: .ignore,
        match: .init(field: .identifier, comparison: .startsWith, value: "utility")))
    var discovery = WindowDiscovery<WindowID>()
    let gate = OwnerGate(clock: { 0 })
    var recovery = Recovery()
    var known: [WindowID: WindowID] = [:]
    func observe(
      _ listed: [WindowID], direct: WindowID? = nil, onScreen: Bool = true,
      missingSubrole: Bool = false, zeroNumber: Bool = false
    ) throws {
      let identity = WindowIdentity<WindowID> { element, number in
        number = zeroNumber && element == b ? 0 : UInt32(element.number)
        return .success
      }
      let windows = discovery.windows(
        listed: listed, direct: direct, ownPID: 1,
        known: known, standalone: { desk.routes.tile(for: $0) != nil },
        identify: { element in
          identity.number(of: element, owner: a.pid, gate: gate).map {
            WindowID(pid: a.pid, number: $0)
          }
        },
        candidate: { id, _ in
          let subrole = id == c ? "AXSystemFloatingWindow" : "AXStandardWindow"
          return WindowCandidate(
            id: id, role: "AXWindow", subrole: id == b && missingSubrole ? nil : subrole)
        },
        confirmed: { id, element in
          onScreen
            || (known[id] == element && desk.routes.isParkedStandalone(id, in: session.concealer))
        })
      let change = desk.routes.reconcile(listed: windows.map(\.0), alive: [a, b, c, other]) {
        _ in nil
      }
      for id in change.closed { known[id] = nil }
      for (id, element) in windows { known[id] = element }
      var delta = change.delta
      var decisions: [WindowID: Adoption] = [:]
      for id in delta.added {
        decisions[id] = recovery.listingDecision(for: key(id)) {
          config.adoption(
            of: "editor", resizable: id != b, identifier: id == other ? "utility" : nil)
        }
      }
      delta.added.removeAll { decisions[$0] == nil }
      if session.apply(
        delta, decisions: decisions, fixed: [b], recovery: &recovery, key: desk.key)
      {
        _ = try session.showShown(desktop: desk).get()
      }
    }

    try observe([a], direct: c)
    try observe([a, c], direct: other)
    if arrival == .listedWithoutEvent {
      try observe([a, b, c, other])
    } else if arrival == .incompleteCreation {
      discovery.remember(b)
    } else {
      try observe(
        [a, c, other], direct: b, onScreen: arrival != .delayedVisibility,
        missingSubrole: arrival == .delayedSubrole, zeroNumber: arrival == .delayedNumber)
    }
    let delayed = [Arrival.delayedVisibility, .delayedSubrole, .delayedNumber, .incompleteCreation]
      .contains(arrival)
    if delayed {
      #expect(session.model.spaces.map(\.windows) == [[a], []])
      #expect(desk.routes.name(of: b) == nil && !desk.physical.moved.contains(b))
      try observe([a, c, other])  // no repeat event: the held element confirms
    }
    let first = try #require(desk.routes.name(of: b))
    if arrival == .neverListed { try observe([a, c, other], direct: b) }
    if arrival == .subroleGapBeforeLeaving || arrival == .numberGapBeforeLeaving {
      try observe(
        [a, c, other], missingSubrole: arrival == .subroleGapBeforeLeaving,
        zeroNumber: arrival == .numberGapBeforeLeaving)
      #expect(desk.target(b) == nil && !desk.physical.moved.contains(b))
    }
    if arrival == .listedBeforeLeaving { try observe([a, b, c, other]) }
    try observe([a, c, other])
    #expect(session.model.spaces.map(\.windows) == [[a, b], []])
    #expect(session.model.space(work)?.floating == [b])
    #expect(desk.target(b) == b && desk.target(c) == nil)
    let hidden = try session.show(away, raise: false, desktop: desk).get()
    #expect(hidden.concealed == [a, b])
    #expect(session.concealer.concealed[other] != nil)  // an Ignore-rule window follows its Space
    if arrival == .listedWhileParked { try observe([a, b, c, other], onScreen: false) }
    if arrival == .subroleGapWhileParked || arrival == .numberGapWhileParked {
      try observe(
        [a, c, other], onScreen: false, missingSubrole: arrival == .subroleGapWhileParked,
        zeroNumber: arrival == .numberGapWhileParked)
      #expect(desk.target(b) == nil && desk.routes.tile(for: b) == nil)
    }
    try observe(arrival == .listCatchesUp ? [b, a, b, other, c] : [a, other, c], onScreen: false)
    #expect(Concealer.exposure(desk.physical.frames[b]!, on: desk.screens) == 0)
    #expect(desk.saved.hidden.first { $0.window == key(b) }?.restore == home)
    let shown = try session.show(work, raise: false, desktop: desk).get()
    #expect(shown.revealed == [a, b] && session.concealer.concealed[other] == nil)
    #expect(desk.physical.frames[b] == home && desk.saved.hidden.isEmpty)
    #expect(desk.routes.name(of: b) == first)
    #expect(session.model.spaces.map(\.windows) == [[a, b], []])
    #expect(session.model.space(work)?.floating == [b])
    #expect(desk.physical.moved.filter { $0 == b } == [b, b])
    #expect(!desk.physical.moved.contains(c))
  }

  @Test(arguments: [false, true])
  func anOrderedOutCloseExpiresWithoutEvictingTabsOrParkedWindows(losesSubrole: Bool) throws {
    let desk = TabDesktop()
    var session = makeSession()
    var discovery = WindowDiscovery<WindowID>()
    let alive: Set = [a, b, c, other]
    @discardableResult
    func poll(_ time: Double, _ listed: [WindowID], focus: WindowID? = nil)
      -> NativeTabRouting<String>.Change
    {
      let found = discovery.windows(
        listed: listed, direct: focus, ownPID: 1, identify: { $0 },
        candidate: { id, _ in
          let missing = losesSubrole && id == other && !listed.contains(id)
          return WindowCandidate(
            id: id, role: "AXWindow", subrole: missing ? nil : "AXStandardWindow")
        }, confirmed: { _, _ in false })
      let before = desk.routes
      let change = desk.routes.reconcile(
        listed: found.map(\.0), alive: alive, listing: discovery.listing, now: time,
        orderedOut: { !before.isParkedStandalone($0, in: session.concealer) },
        bar: { $0 == a || $0 == b ? "bar" : nil })
      discovery.forget(change.closed)
      session.apply(change.delta, desk: desk)
      return change
    }

    poll(0, [a, other, c], focus: other)
    let names = [a, other, c].map(desk.routes.name)
    let original = session.model
    _ = try session.concealer.conceal(c, screens: desk.screens, client: desk.client).get()
    let limit = WindowTracker.unlistedTimeout
    poll(1, [b])
    poll(limit, [b, other])
    #expect(session.model == original && desk.routes.name(of: other) == names[1])
    poll(limit + 1, [b])
    #expect(poll(2 * limit, [b]).closed.isEmpty)
    #expect(session.model == original && discovery.remembers(other, as: other))
    let expired = poll(2 * limit + 1, [b])
    #expect(expired.closed == [other] && expired.delta.removed == [other])
    #expect(!discovery.remembers(other, as: other) && desk.routes.name(of: other) == nil)
    #expect(session.model.spaces.map(\.windows) == [[a, c], []])
    #expect(session.concealer.concealed[c]?.restore == home)
    #expect(poll(3 * limit, [a, c]).closed.isEmpty)
    #expect([a, c].map(desk.routes.name) == [names[0], names[2]])
    #expect(session.model.spaces.map(\.windows) == [[a, c], []])
  }

  @Test(arguments: [false, true])
  func failedWindowListPreservesTilesUntilAnExplicitAnswer(focused: Bool) {
    let desk = TabDesktop()
    var session = makeSession()
    let space = session.model.focusedSpace
    var discovery = WindowDiscovery<WindowID>()
    func observe(_ listed: [WindowID]?, direct: WindowID? = nil, visible: Bool = true)
      -> NativeTabRouting<String>.Change
    {
      let found = discovery.windows(
        listed: listed, direct: direct, ownPID: 1, identify: { $0 },
        candidate: { id, _ in
          WindowCandidate(id: id, role: "AXWindow", subrole: "AXStandardWindow")
        }, confirmed: { id, _ in visible && id == direct })
      let change = desk.routes.reconcile(
        listed: found.map(\.0), alive: listed == nil ? [] : [a, b, c, other], afterPause: true,
        listing: discovery.listing
      ) { $0 == a ? "bar" : nil }
      session.apply(change.delta, desk: desk)
      let scheduled = session.reflows.recover(
        from: discovery.listing, listed: desk.routes.listed, shown: [space], settling: false)
      #expect(!scheduled)
      return change
    }
    func tiles() -> [WindowFrame] {
      let windows = session.model.spaces[0].windows.filter { desk.target($0) != nil }
      return StackLayout.arrange(LayoutInput(bounds: bounds, windows: windows)).tiles
    }

    _ = observe([c, a, other])
    _ = observe([c, a])  // The other window is on another macOS Space.
    let original = tiles()
    #expect(original.map(\.window) == [c, a])
    let names = [c, a, other].map(desk.routes.name)
    for answer: [WindowID]? in [nil, [c, a]] {
      let change = observe(answer, direct: focused ? c : nil)
      #expect(change.delta.isEmpty && change.closed.isEmpty && change.retargeted.isEmpty)
      #expect([c, a, other].map(desk.routes.name) == names)
      #expect(tiles() == original && session.reflows.pending.isEmpty)
    }

    let unconfirmed = observe(nil, direct: b, visible: false)
    #expect(unconfirmed.delta.isEmpty && desk.routes.name(of: b) == nil)
    let arrival = observe(nil, direct: b)
    #expect(arrival.delta.added == [b] && arrival.closed.isEmpty)
    #expect(session.model.spaces[0].windows == [c, a, other, b])
    #expect([c, a, other, b].compactMap(desk.target) == [c, a, b])
    let empty = observe([])
    #expect(empty.delta.listingChanged && empty.closed.isEmpty)
    #expect(tiles().isEmpty)
    #expect([c, a, other, b].allSatisfy { desk.routes.name(of: $0) != nil })
  }

  @Test func relistingAfterASwitchCompletesTheSkippedHide() throws {
    let desk = TabDesktop()
    var session = makeSession()
    let work = session.model.focusedSpace
    var recovery = Recovery()
    func observe(_ listed: [WindowID]) throws {
      let change = desk.routes.reconcile(listed: listed, alive: [a, b, c]) { _ in nil }
      if session.apply(
        change.delta, decisions: [b: .place(space: nil, floating: true)], fixed: [],
        recovery: &recovery, key: desk.key)
      {
        _ = try session.showShown(desktop: desk).get()
      }
    }
    try observe([a, b, c])
    try observe([a, c])
    _ = try session.show(session.model.spaceOrder[1], raise: false, desktop: desk).get()
    #expect(desk.target(b) == nil && desk.physical.frames[b] == home)
    try observe([b, c, a])
    #expect(Concealer.exposure(desk.physical.frames[b]!, on: desk.screens) == 0)
    #expect(session.model.spaces.map(\.windows) == [[a, b, c], []])
    _ = try session.show(work, raise: false, desktop: desk).get()
    #expect(desk.physical.frames[b] == home && session.model.space(work)?.floating == [b])
  }

  @Test(arguments: [false, true])
  func repeatedSwitchesKeepTheTileAndOnlyMoveItsSelectedHost(floating: Bool) throws {
    let desk = TabDesktop()
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Elsewhere"]))
    session.model.adopt(other)
    let first = desk.select(a)
    #expect(first.added == [a])
    session.model.adopt(a, as: .place(space: nil, floating: floating))
    session.model.focus(other)
    session.model.focus(a)
    let before = session.model
    let space = try #require(session.model.space(session.model.focusedSpace))
    var input = LayoutInput(
      bounds: bounds, windows: space.windows, floating: space.floating,
      frames: [a: home, other: home])
    var state = SpaceLayoutState(layout: .stack)
    let resized = state.resize(a, axis: .columns, by: 60, in: &input)
    #expect(resized)
    let pass = LayoutPass(
      space: space, screen: 1, role: .builtIn, layout: .stack, state: state, input: input)
    let tile = try #require(pass.placed.first { $0.window == a })
    let name = try #require(desk.routes.name(of: a))
    let renamed = desk.routes.rename(name, to: "Work")
    #expect(renamed)
    var applier = FrameApplier()
    for host in [b, c, b, a, c] {
      let original = desk.physical.frames
      let delta = desk.select(host)
      #expect(delta.added.isEmpty && delta.removed.isEmpty && !delta.listingChanged)
      session.apply(delta, desk: desk)
      #expect(session.model == before)
      #expect(desk.routes.tile(for: host) == a)
      #expect([a, b, c].compactMap(desk.target) == [host])
      let stale = host == b ? a : b
      #expect(desk.routes.tile(for: stale) == nil)
      let changed = desk.routes.updateTitle("Late title", of: stale)
      #expect(!changed)
      let currentSpace = try #require(session.model.space(space.id))
      let summaries = currentSpace.windows.map { id in
        WindowSummary(
          id: id, app: "Editor", title: desk.routes.title(of: id), name: desk.routes.name(of: id),
          space: space.id, active: session.model.focusTarget == id,
          floating: currentSpace.floating.contains(id))
      }
      let summary = try #require(summaries.first { $0.id == a })
      #expect(summary.name?.target == host && summary.name?.nickname == "Work")
      #expect(summary.title == "Document \(host.number)")
      #expect(summary.active && summary.floating == floating)
      #expect(AppBar.labels(summaries) == ["Editor", "Work"])
      var report = FrameReport()
      let current = applier.read([a], client: desk.client, report: &report)
      applier.apply([tile], current: current, now: 0, client: desk.client, report: &report)
      #expect(desk.physical.frames[host] == tile.frame.integral)
      for id in [a, b, c, other] where id != host {
        #expect(desk.physical.frames[id] == original[id])
      }
    }
    #expect(desk.physical.moved == [b, c, a])
  }

  @Test func hiddenSwitchesRetainOneRestoreFrameAndRevealAndRaiseTheCurrentTab() throws {
    let desk = TabDesktop()
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    let work = session.model.focusedSpace
    let second = session.model.spaceOrder[1]
    session.apply(desk.select(a), desk: desk)
    session.model.focus(a)
    session.setup.displaysChanged(
      [
        DisplayDescriptor(
          id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1200, height: 800))
      ],
      model: session.model, saved: [:])
    _ = try session.show(second, raise: false, desktop: desk).get()
    let hidden = session.model
    for host in [b, a, b, c] {
      session.apply(desk.select(host), desk: desk)
      #expect(session.model == hidden)
      #expect(session.save(to: desk))
      #expect(desk.saved.hidden.map(\.window) == [key(host)])
      #expect(desk.saved.spaces.first?.windows == [key(host)])
      try session.concealer.repark(a, screens: desk.screens, client: desk.client).get()
      #expect(session.concealer.concealed[a]?.restore == home)
      let parked = try #require(desk.physical.frames[host])
      #expect(Concealer.exposure(parked, on: desk.screens) == 0)
      #expect(desk.raised.isEmpty)
    }
    desk.physical.writes[c] = 0
    guard case .failure = session.show(work, raise: true, desktop: desk) else {
      Issue.record("A rejected reveal must retain the hide")
      return
    }
    #expect(session.model == hidden && desk.raised.isEmpty)
    #expect(desk.saved.hidden.map(\.window) == [key(c)])
    desk.physical.writes[c] = nil
    _ = try session.show(work, raise: true, desktop: desk).get()
    #expect(desk.physical.frames[c] == home && desk.raised == [c])
    #expect(desk.saved.hidden.isEmpty && session.concealer.concealed.isEmpty)
    #expect(desk.physical.moved == [a, b, c, c])
  }

  @Test(arguments: [false, true])
  func pauseAfterSelectedTabClosesRestoresTheProvenSurvivor(refused: Bool) throws {
    let desk = TabDesktop()
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    session.apply(desk.select(a), desk: desk)
    _ = try session.concealer.conceal(a, screens: desk.screens, client: desk.client).get()
    session.model.focusSpace(session.model.spaceOrder[1])
    session.apply(desk.select(b), desk: desk)
    try session.concealer.repark(a, screens: desk.screens, client: desk.client).get()
    #expect(session.save(to: desk))
    #expect(desk.saved.hidden.map(\.window) == [key(b)])

    desk.physical.frames[b] = nil
    desk.owner = nil
    desk.listedWithoutBar = a
    if desk.routes.closedForPause(a, alive: [a], listed: [a], sameLifetime: { $0 == a }) {
      session.concealer.forget(a)
    }
    var recovery = Recovery()
    func pause() -> [WindowID] {
      recovery.revealForPause(
        live: { _ in true }, concealer: &session.concealer, appHidden: { _ in false },
        screens: desk.screens, client: desk.client)
    }
    if refused {
      desk.physical.writes[a] = 0
      #expect(pause() == [a])
      #expect(session.save(to: desk))
      #expect(desk.saved.hidden.map(\.window) == [key(a)])
      #expect(desk.saved.hidden.first?.restore == home)
      desk.physical.writes[a] = nil
    }
    #expect(pause().isEmpty)
    #expect(desk.physical.moved == [a, b, a])
    #expect(desk.physical.frames[a] == home)
    #expect(session.save(to: desk))
    #expect(desk.saved.hidden.isEmpty)
  }

  @Test(arguments: [a, c])
  func pauseDuringTakeoverBackoffKeepsTheSurvivingTab(survivor: WindowID) throws {
    let desk = TabDesktop()
    desk.select(a)
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    session.model.adopt(a, floating: true)
    _ = try session.concealer.conceal(a, screens: desk.screens, client: desk.client).get()
    session.model.focusSpace(session.model.spaceOrder[1])
    #expect(session.save(to: desk))
    var recovery = Recovery(desk.saved)
    var concealer = Concealer()
    desk.physical.frameTimeouts.insert(a)
    func retry(_ now: Double) {
      _ = recovery.retry(
        live: { _ in true }, now: now, concealer: &concealer, screens: desk.screens,
        client: desk.client)
    }
    retry(0)
    desk.physical.frameTimeouts.remove(a)
    if survivor != a {
      desk.select(survivor)
      desk.physical.frames[survivor] = desk.physical.frames[a]
      recovery.retarget(a, from: key(a), to: key(survivor))
    }
    desk.select(b)
    recovery.retarget(a, from: key(survivor), to: key(b))
    retry(2)
    #expect(concealer.concealed.isEmpty && recovery.leftover.hidden.first?.window == key(b))

    desk.physical.frames[b] = nil
    desk.owner = nil
    func started(_: Int32) -> Double? { 1 }
    func pause() -> [WindowID] {
      let pending = recovery.pruneForPause(started: started, alive: [survivor]) { tile, old in
        guard desk.key(tile) == old,
          !desk.routes.closedForPause(
            tile, alive: [survivor], listed: [survivor], sameLifetime: { $0 == survivor })
        else { return nil }
        return desk.key(tile)
      }
      let client = RoutedClient(desk.physical) { host in
        pending[host].flatMap(desk.target) == host ? host : nil
      }
      return recovery.revealForPause(
        live: { $0.started == 1 }, concealer: &concealer, appHidden: { _ in false },
        screens: desk.screens, client: client)
    }
    #expect(pause() == [survivor])  // Selection not yet verified.
    desk.listedWithoutBar = survivor
    desk.physical.writes[survivor] = 0
    #expect(pause() == [survivor])
    let saved = RecoveryState(
      model: session.model, shown: session.model.focusedSpace, concealer: concealer,
      carried: recovery, key: desk.key)
    let expected = RecoveryRecord(
      window: key(survivor), restore: home, parked: desk.physical.frames[survivor])
    #expect(saved.hidden == [expected])
    #expect(desk.physical.moved == [a])
    desk.physical.writes[survivor] = nil
    #expect(pause().isEmpty && recovery.leftover.hidden.isEmpty)
    #expect(desk.physical.frames[survivor] == home && desk.physical.moved == [a, survivor])
  }

  @Test func pauseDoesNotTransferAHideToARecycledNumber() {
    let desk = TabDesktop()
    desk.select(a)
    desk.select(b)
    let closed = desk.routes.closedForPause(a, alive: [a], listed: [a]) { _ in false }
    #expect(closed)
    #expect(desk.routes.tile(for: a) == nil)
  }

  @Test func missedAndReorderedEventsNeverActOnTheLastKnownHost() throws {
    let desk = TabDesktop()
    desk.select(a)
    var concealer = Concealer()
    _ = try concealer.conceal(a, screens: desk.screens, client: desk.client).get()
    desk.owner = b  // Selection changed before the notification or poll.
    #expect(desk.client.frame(of: a) == .failure(.rejected))
    for gap: [WindowID]? in [nil, []] {
      let change = desk.routes.reconcile(listed: gap, alive: [a, b]) { _ in nil }
      #expect(change.delta.isEmpty)
      #expect(desk.routes.tile(for: a) == nil && desk.routes.name(of: a)?.target == nil)
      #expect(desk.key(a) == key(a))
      #expect(!desk.routes.isParkedStandalone(a, in: concealer))
      desk.activate(a)
      #expect(throws: ConcealError.self) {
        try concealer.reveal(a, screens: desk.screens, client: desk.client).get()
      }
      #expect(concealer.concealed[a]?.restore == home)
    }
    #expect(desk.physical.moved == [a] && desk.raised.isEmpty)
    #expect(!desk.select(b).listingChanged)
    desk.physical.unreadable.insert(b)
    #expect(throws: ConcealError.self) {
      try concealer.repark(a, screens: desk.screens, client: desk.client).get()
    }
    #expect(concealer.concealed[a]?.restore == home && desk.key(a) == key(b))
    desk.physical.unreadable.remove(b)
    try concealer.repark(a, screens: desk.screens, client: desk.client).get()
    try concealer.reveal(a, screens: desk.screens, client: desk.client).get()
    #expect(desk.physical.moved == [a, b, b])
  }

  @Test func missedBarOnSwitchBackReservesOneTileUntilSelectionIsProven() throws {
    let desk = TabDesktop()
    var session = SpaceSession(model: SpaceModel(names: ["Work"]))
    session.apply(desk.select(a), desk: desk)
    session.model.focus(a)
    let original = session.model
    #expect(!desk.select(b).listingChanged)
    desk.owner = nil
    let missing = desk.routes.reconcile(listed: [a], alive: [a, b]) { _ in nil }
    #expect(missing.delta.isEmpty && missing.retargeted == [a])
    #expect(desk.key(a) == key(a) && desk.target(a) == nil)
    #expect(desk.routes.tile(for: a) == nil && desk.routes.tile(for: b) == nil)
    for host in [a, b, a] {
      let delta = desk.select(host, alive: [a, b])
      #expect(delta.isEmpty)
      session.apply(delta, desk: desk)
      #expect(session.model == original && desk.routes.tile(for: host) == a)
      let space = try #require(session.model.space(session.model.focusedSpace))
      #expect(space.windows.compactMap(desk.target) == [host])
      let rows = space.windows.map {
        WindowSummary(
          id: $0, app: "Editor", title: desk.routes.title(of: $0), name: desk.routes.name(of: $0),
          space: space.id, active: space.lastFocus == $0, floating: false)
      }
      #expect(AppBar.labels(rows).count == 1)
      #expect(rows.first?.title == "Document \(host.number)")
    }
  }

  @Test(arguments: [false, true])
  func closingSelectedTabKeepsTheHiddenSurvivorOnWork(gap: Bool) throws {
    let desk = TabDesktop()
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    let work = session.model.focusedSpace
    desk.select(a)
    session.model.adopt(a, floating: true)
    session.model.focus(a)
    #expect(!desk.select(b).listingChanged)
    _ = try session.concealer.conceal(a, screens: desk.screens, client: desk.client).get()
    session.model.focusSpace(session.model.spaceOrder[1])
    let hidden = session.model
    desk.owner = nil
    desk.listedWithoutBar = a
    if gap {
      let empty = desk.routes.reconcile(listed: [], alive: [a]) { _ in nil }
      #expect(empty.delta.isEmpty && desk.target(a) == nil && desk.key(a) == key(b))
    }
    for _ in 0...WindowTracker.closureMisses {
      let change = desk.routes.reconcile(listed: [a], alive: [a]) { _ in nil }
      #expect(change.delta.isEmpty)
      for id in change.delta.added { session.model.adopt(id) }
      for id in change.delta.removed { session.remove(id) }
      #expect(session.model == hidden && session.model.spaceID(containing: a) == work)
      #expect(session.save(to: desk))
      #expect(desk.saved.hidden.map(\.window) == [key(a)])
      #expect(desk.saved.hidden.first?.restore == home)
      #expect(desk.saved.spaces.first?.windows == [key(a)])
    }
    #expect(desk.routes.tile(for: a) == a && desk.target(a) == a)
    try session.concealer.repark(a, screens: desk.screens, client: desk.client).get()
    try session.concealer.reveal(a, screens: desk.screens, client: desk.client).get()
    desk.activate(a)
    #expect(desk.physical.frames[a] == home && desk.raised == [a])
  }

  @Test func lateBarProofKeepsOneOwnerAndTheParkedHostsRestoreFrame() throws {
    let desk = TabDesktop()
    desk.select(a)
    let independent = desk.routes.reconcile(listed: [b], alive: [a, b]) { _ in nil }
    #expect(independent.delta.added == [b])
    var session = SpaceSession(model: SpaceModel(names: ["Work"]))
    session.model.adopt(a)
    session.model.adopt(b)
    var recovery = Recovery()
    _ = try session.concealer.conceal(b, screens: desk.screens, client: desk.client).get()
    desk.owner = b
    let proven = desk.routes.reconcile(listed: [b], alive: [a, b]) { _ in "bar" }
    #expect(proven.delta.removed == [b] && proven.delta.added.isEmpty)
    session.apply(proven.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(session.concealer.concealed[a]?.restore == home)
    #expect(session.concealer.concealed[b] == nil)
    try session.concealer.reveal(a, screens: desk.screens, client: desk.client).get()
    #expect(desk.physical.frames[b] == home)
    for host in [a, b] {
      #expect(desk.select(host).isEmpty)
      #expect(desk.routes.tile(for: host) == a && [a, b].compactMap(desk.target) == [host])
    }
  }

  @Test(arguments: [a, b])
  func hiddenDetachKeepsTwoRestoreFramesUntilBothWindowsReturn(survivor: WindowID) throws {
    let desk = TabDesktop()
    var session = shownSession(desk, host: b)
    var recovery = Recovery()
    let work = session.model.focusedSpace
    let second = session.model.spaceOrder[1]
    _ = try session.show(second, raise: false, desktop: desk).get()
    desk.physical.frames[a] = desk.physical.frames[b]
    desk.owner = survivor
    let split = desk.routes.reconcile(listed: [a, b], alive: [a, b]) {
      $0 == survivor ? "bar" : nil
    }
    let detached = try #require(split.delta.added.first)
    let host = survivor == a ? b : a
    session.apply(split.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(session.model.space(work)?.windows == [a, detached])
    #expect(session.model.space(work)?.lastFocus == a && session.model.focusedSpace == second)
    _ = try session.showShown(desktop: desk).get()
    #expect(Set(desk.saved.hidden.map(\.window)) == [key(a), key(b)])
    #expect(desk.saved.hidden.allSatisfy { $0.restore == home })
    #expect(desk.saved.spaces.first?.windows == [key(survivor), key(host)])

    desk.physical.writes[host] = 0
    guard case .failure = session.show(work, raise: true, desktop: desk) else {
      Issue.record("Refusing the second reveal must keep the Space hidden")
      return
    }
    #expect(desk.raised.isEmpty && session.model.focusedSpace == second)
    #expect(Set(desk.saved.hidden.map(\.window)) == [key(a), key(b)])
    desk.physical.writes[host] = nil
    _ = try session.show(work, raise: true, desktop: desk).get()
    #expect(desk.physical.frames[a] == home && desk.physical.frames[b] == home)
    #expect(desk.saved.hidden.isEmpty && desk.raised == [survivor])
  }

  @Test func failedTakeoverSplitsByPhysicalKeyAndSurvivesARejoin() throws {
    let desk = TabDesktop()
    var session = shownSession(desk, host: b)
    let work = session.model.focusedSpace
    _ = try session.show(session.model.spaceOrder[1], raise: false, desktop: desk).get()
    let parked = try #require(desk.physical.frames[b])
    desk.physical.frames[a] = parked
    var recovery = Recovery(desk.saved)
    session.concealer = Concealer()
    recovery.retarget(a, from: key(a), to: key(b))
    desk.physical.unreadable.insert(b)
    _ = session.retryRecovery(&recovery, now: 0, settling: false, desktop: desk)
    let split = desk.routes.reconcile(listed: [a, b], alive: [a, b]) { $0 == b ? "bar" : nil }
    let detached = try #require(split.delta.added.first)
    session.apply(split.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(Set(recovery.pending(live: { _ in true })) == [a, detached])
    desk.physical.unreadable.remove(b)
    _ = session.retryRecovery(&recovery, now: 5, settling: false, desktop: desk)
    #expect(recovery.leftover.hidden.isEmpty)
    #expect(session.concealer.concealed[detached]?.restore == home)
    #expect(session.concealer.concealed[a]?.restore == home)

    desk.owner = a
    let joined = desk.routes.reconcile(listed: [a], alive: [a, b]) { _ in "bar" }
    session.apply(joined.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(session.model.space(work)?.windows == [a])
    #expect(session.save(to: desk))
    #expect(desk.saved.hidden == [RecoveryRecord(window: key(a), restore: home, parked: parked)])
    _ = try session.show(work, raise: true, desktop: desk).get()
    #expect(desk.physical.frames[a] == home && desk.raised == [a])
    #expect(desk.saved.hidden.isEmpty)
  }

  @Test func aClosingSelectionDoesNotEraseItsSiblingsSimultaneousJoin() throws {
    let desk = TabDesktop()
    var session = shownSession(desk, host: b)
    var recovery = Recovery()
    _ = try session.show(session.model.spaceOrder[1], raise: false, desktop: desk).get()
    desk.physical.frames[a] = desk.physical.frames[b]
    let first = desk.routes.reconcile(listed: [c], alive: [a, c]) { _ in "destination" }
    session.apply(first.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(session.concealer.concealed[a]?.restore == home)
    let joined = desk.routes.reconcile(listed: [a], alive: [a, c]) { _ in "destination" }
    session.apply(joined.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(joined.closed == [b] && joined.delta.removed == [a])
    #expect(session.model.focusTarget == c && desk.routes.tile(for: a) == c)
    #expect(session.concealer.concealed[c]?.restore == home)
    #expect(session.save(to: desk))
    #expect(desk.saved.hidden.map(\.window) == [key(a)])
  }

  @Test(arguments: [Set<WindowID>(), [a], [b], [a, b]], [a, b])
  func mergeKeepsSurvivorsHome(refused: Set<WindowID>, selected: WindowID) throws {
    try checkMerge(firstListing: [a, b], refused: refused, selected: selected)
  }

  @Test(arguments: [Set<WindowID>(), [a]], [a, b])
  func savedWindowFirstSeenOnSharedBarKeepsSurvivorsHome(
    refused: Set<WindowID>, selected: WindowID
  ) throws {
    try checkMerge(firstListing: [a], refused: refused, selected: selected)
  }

  private func checkMerge(
    firstListing: [WindowID], refused: Set<WindowID>, selected: WindowID
  ) throws {
    let desk = TabDesktop()
    desk.physical.frames[b] = CGRect(x: 640, y: 70, width: 480, height: 350)
    var prior = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    for id in [a, b] {
      prior.model.adopt(id, floating: true)
      _ = try prior.concealer.conceal(id, screens: desk.screens, client: desk.physical).get()
    }
    prior.model.focusSpace(prior.model.spaceOrder[1])
    var saved = RecoveryState(
      model: prior.model, shown: prior.model.focusedSpace, concealer: prior.concealer, key: key)
    // A timeout stalls later reads for the same app. Exercise both takeover orders.
    if selected == b { saved.hidden.reverse() }
    var recovery = Recovery(saved)
    var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
    let work = session.model.focusedSpace
    session.model.focusSpace(session.model.spaceOrder[1])
    let first = desk.routes.reconcile(listed: firstListing, alive: [a, b]) {
      $0 == a ? "bar" : nil
    }
    session.apply(first.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    session.model.focus(a)
    session.model.focusSpace(session.model.spaceOrder[1])
    session.setup.displaysChanged([display], model: session.model, saved: [:])
    session.setup.show(session.model.focusedSpace)
    desk.physical.unreadable = refused
    _ = session.retryRecovery(&recovery, now: 0, settling: false, desktop: desk)
    desk.physical.unreadable = []

    for host in [b, selected] {
      desk.owner = host
      var next = desk.routes
      let change = next.reconcile(listed: [host], alive: [a, b]) { _ in "bar" }
      recovery.retarget(change.retargeted, from: desk.key) { next.recoveryTarget(of: $0).map(key) }
      desk.routes = next
      if !change.delta.isEmpty {
        session.apply(change.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
      }
      #expect(session.model.space(work)?.windows == [a])
      #expect(session.model.space(work)?.lastFocus == a)
      #expect(session.model.focusedSpace == session.model.spaceOrder[1])
      #expect(session.concealer.concealed.count + recovery.leftover.hidden.count == 1)
      if !recovery.leftover.hidden.isEmpty {
        #expect(recovery.pending(live: { _ in true }) == [a])
      }
      let saved = RecoveryState(
        model: session.model, shown: session.model.focusedSpace, concealer: session.concealer,
        carried: recovery, key: desk.key)
      #expect(saved.spaces.first?.windows == [key(host)])
      #expect(saved.spaces.first?.floating == [key(host)])
      #expect(saved.hidden.map(\.window) == [key(host)])
      #expect(saved.hidden.map(\.restore) == [home])
    }

    _ = session.retryRecovery(&recovery, now: 1, force: true, settling: false, desktop: desk)
    #expect(recovery.leftover.hidden.isEmpty && session.concealer.concealed[a]?.restore == home)
    _ = try session.show(work, raise: true, desktop: desk).get()
    #expect(desk.physical.frames[selected] == home && desk.raised == [selected])
    #expect(desk.saved.hidden.isEmpty && session.model.focusTarget == a)
    let held = recovery.revealAll(
      live: { desk.routes.tile(for: $0.id) != nil }, now: 2, concealer: &session.concealer,
      screens: desk.screens, client: desk.client)
    #expect(held.isEmpty && session.concealer.concealed.isEmpty)
    #expect(desk.physical.frames[selected] == home)
  }

  @Test func ignoredDetachReturnsTheParkedWindowWithoutManagingIt() throws {
    let desk = TabDesktop()
    var session = shownSession(desk, host: b)
    var recovery = Recovery()
    _ = try session.show(session.model.spaceOrder[1], raise: false, desktop: desk).get()
    desk.physical.frames[a] = desk.physical.frames[b]
    var delta = desk.routes.reconcile(listed: [a, b], alive: [a, b]) { $0 == b ? "bar" : nil }.delta
    let ignored = try #require(delta.added.first)
    delta.added.removeAll()
    session.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    desk.physical.writes[a] = 0
    guard case .failure = session.showShown(desktop: desk) else {
      Issue.record("An ignored but still parked window needs a confirmed return")
      return
    }
    #expect(Set(desk.saved.hidden.map(\.window)) == [key(a), key(b)])
    desk.physical.writes[a] = nil
    _ = try session.showShown(desktop: desk).get()
    #expect(session.model.spaceID(containing: ignored) == nil && desk.physical.frames[a] == home)
    #expect(desk.saved.hidden.map(\.window) == [key(b)] && desk.raised.isEmpty)
  }

  @Test func theLastCloseRetiresTheHiddenTileButNotAnIndependentReusedNumber() throws {
    let desk = TabDesktop()
    var session = shownSession(desk, host: b)
    var recovery = Recovery()
    _ = try session.show(session.model.spaceOrder[1], raise: false, desktop: desk).get()
    let reused = desk.routes.reconcile(listed: [a, b], alive: [a, b], replaced: [a]) {
      $0 == b ? "bar" : nil
    }
    let fresh = try #require(reused.delta.added.first)
    session.apply(reused.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    #expect(session.model.focusTarget == fresh && session.concealer.concealed[fresh] == nil)
    for miss in 1...WindowTracker.closureMisses {
      let change = desk.routes.reconcile(listed: [a], alive: [a]) { _ in nil }
      session.apply(change.delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
      #expect(session.save(to: desk))
      let expected = miss == WindowTracker.closureMisses ? [] : [key(b)]
      #expect(desk.saved.hidden.map(\.window) == expected)
      #expect(desk.target(fresh) == a && session.model.focusTarget == fresh)
    }
  }

  @Test func missingBarAfterClosureStillChecksForAnUnseenTabBeforeWriting() throws {
    let desk = TabDesktop()
    desk.select(a, alive: [a, b, c])
    desk.select(b, alive: [a, b, c])
    for _ in 0..<WindowTracker.closureMisses {
      desk.select(b, alive: [b, c])
    }
    let missing = desk.routes.reconcile(listed: [b], alive: [b, c]) { _ in nil }
    #expect(missing.delta.isEmpty && desk.key(a) == key(b))
    desk.owner = nil
    #expect(desk.target(a) == nil)
    desk.owner = c
    #expect(throws: FrameError.rejected) {
      try desk.client.setFrame(bounds, current: home, of: a).get()
    }
    desk.activate(a)
    #expect(desk.physical.moved.isEmpty && desk.raised.isEmpty)
    #expect(!desk.select(c, alive: [b, c]).listingChanged)
    try desk.client.setFrame(bounds, current: home, of: a).get()
    #expect(desk.physical.moved == [c] && desk.physical.frames[b] == home)
  }

  @Test func closingTheFirstHostAndLosingTheBarDoNotRetireTheTile() throws {
    let desk = TabDesktop()
    var session = SpaceSession(model: SpaceModel(names: ["Work"]))
    session.apply(desk.select(a), desk: desk)
    session.model.focus(a)
    let before = session.model
    let gap = desk.routes.reconcile(listed: [], alive: []) { _ in nil }
    #expect(gap.delta.isEmpty)
    #expect(!desk.select(b, alive: [b]).listingChanged)
    for _ in 0..<WindowTracker.closureMisses {
      let change = desk.routes.reconcile(listed: [b], alive: [b]) { _ in nil }
      #expect(change.delta.isEmpty)
      #expect(desk.routes.tile(for: b) == a && desk.target(a) == b)
    }
    #expect(session.model == before)
    _ = try session.concealer.conceal(a, screens: desk.screens, client: desk.client).get()
    let quit = desk.routes.terminate()
    #expect(quit.removed == [a])
    for id in quit.removed { session.remove(id) }
    #expect(session.model.focusTarget == nil && session.concealer.concealed.isEmpty)
    #expect(desk.target(a) == nil && desk.routes.tile(for: b) == nil)
  }

  @Test func closureDuringAGapKeepsRecoveryWithoutGuessingFocus() {
    let desk = TabDesktop()
    desk.select(a)
    desk.select(b)
    for _ in 0..<WindowTracker.closureMisses {
      let change = desk.routes.reconcile(listed: [], alive: [a]) { _ in nil }
      #expect(change.delta.isEmpty)
    }
    #expect(desk.key(a) == key(a))
    #expect(desk.target(a) == nil && desk.routes.tile(for: a) == nil)
    desk.activate(a)
    #expect(desk.raised.isEmpty)
    desk.owner = nil
    desk.listedWithoutBar = a
    let back = desk.routes.reconcile(listed: [a], alive: [a]) { _ in nil }
    #expect(back.delta.isEmpty && desk.target(a) == a)
  }

  @Test func aReusedFirstNumberCannotStealTheGroupOrReceiveItsActions() throws {
    let desk = TabDesktop()
    desk.select(a)
    desk.select(b)
    for _ in 0..<WindowTracker.closureMisses {
      #expect(desk.select(b, alive: [b]).isEmpty)
    }
    let change = desk.routes.reconcile(listed: [a, b], alive: [a, b]) {
      $0 == b ? "bar" : nil
    }
    let fresh = try #require(change.delta.added.first)
    #expect(fresh != a && desk.routes.tile(for: a) == fresh)
    #expect(desk.routes.tile(for: b) == a)
    #expect(desk.key(fresh) == key(a) && desk.key(a) == key(b))
    desk.activate(a)
    #expect(desk.raised == [b])
    _ = try desk.client.setFrame(bounds, current: home, of: fresh).get()
    #expect(desk.physical.moved == [a])
  }

  @Test func failedTakeoverFollowsTheSelectedTabAndKeepsItsLogicalOwner() throws {
    let desk = TabDesktop()
    desk.select(a)
    var state = RecoveryState()
    state.hidden = [RecoveryRecord(window: key(a), restore: home)]
    var recovery = Recovery(state)
    var concealer = Concealer()
    desk.physical.unreadable.insert(a)
    let first = recovery.retry(
      live: { _ in true }, now: 0, concealer: &concealer, screens: desk.screens, client: desk.client
    )
    #expect(first.isEmpty)
    desk.select(b)
    recovery.retarget(a, from: key(a), to: key(b))
    #expect(recovery.leftover.hidden == [RecoveryRecord(window: key(b), restore: home)])
    desk.physical.frames[b] = Concealer.parkingSpots(for: home, on: desk.screens).first
    let retry = recovery.retry(
      live: { $0 == key(b) }, now: 5, concealer: &concealer, screens: desk.screens,
      client: desk.client)
    #expect(retry == [a: true] && recovery.leftover.hidden.isEmpty)
    try concealer.reveal(a, screens: desk.screens, client: desk.client).get()
    #expect(desk.physical.moved == [b] && desk.physical.frames[b] == home)
  }
}

extension TabDesktop: CompareDesktop {
  func learnComparisonMinimum(_ window: WindowID, size: CGSize) {
    applier.raiseMinimum(for: window, to: size)
  }
  func setReservedSource(_ source: WindowFrame?) {}
  var comparisonFocus: WindowID? { owner.flatMap { routes.tile(for: $0) } }
  func isCurrent() -> Bool { true }
  func activate(_ window: WindowID, confirming current: @escaping () -> Bool) -> Bool {
    current() && activate(window)
  }
}

private let display = DisplayDescriptor(
  id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1200, height: 800))

/// Tile `a` focused in a shown Work Space, with `host` selected before any Compare.
private func shownSession(_ desk: TabDesktop, host: WindowID = a) -> SpaceSession {
  var session = SpaceSession(model: SpaceModel(names: ["Work", "Home"]))
  session.apply(desk.select(a), desk: desk)
  session.model.focus(a)
  if host != a { session.apply(desk.select(host), desk: desk) }
  session.setup.displaysChanged([display], model: session.model, saved: [:])
  return session
}

@Suite struct NativeTabCompareTests {
  @Test(arguments: ["none", "before", "during"])
  func dismissRestoresTheSelectedHostOfTheComparedTile(when: String) throws {
    let desk = TabDesktop()
    var session = shownSession(desk, host: when == "before" ? b : a)
    let split = try session.startComparison(focused: a, desktop: desk)
    if when == "during" {
      session.apply(desk.select(b), desk: desk)
      desk.physical.frames[b] = split.left  // The selected tab inherits the container's frame.
      #expect(session.save(to: desk))
    }
    let host = try #require(desk.owner)
    let space = try #require(session.model.spaceID(containing: a))
    #expect(host == (when == "none" ? a : b))
    #expect(session.isComparing(a) && !session.isComparing(b) && session.reservesLayout(space))
    #expect(split.left != home && desk.physical.frames[host] == split.left)
    #expect(desk.saved.hidden.map(\.window) == [key(host)])
    #expect(desk.saved.hidden.first?.restore == home)
    let ended = session.endComparison(.dismiss, desktop: desk)
    #expect(ended)
    #expect(desk.physical.frames[host] == home && desk.saved.hidden.isEmpty)
    #expect(session.pendingComparisonReturns.isEmpty && !session.reservesLayout(space))
  }

  @Test(arguments: [false, true])
  func anUnverifiedOwnerOrRefusedWriteKeepsTheBorrowForRetry(refused: Bool) throws {
    let desk = TabDesktop()
    var session = shownSession(desk)
    let split = try session.startComparison(focused: a, desktop: desk)
    let moved = desk.physical.moved
    session.apply(desk.select(b), desk: desk)
    desk.physical.frames[b] = split.left
    if refused {
      desk.physical.writes[b] = 0
    } else {
      desk.owner = nil  // The last known host no longer verifies.
    }
    let ended = session.endComparison(.dismiss, desktop: desk)
    #expect(!ended)
    #expect(session.pendingComparisonReturns == [a] && desk.physical.moved == moved)
    #expect(desk.saved.hidden.map(\.window) == [key(b)])
    #expect(desk.saved.hidden.first?.restore == home)
    desk.physical.writes[b] = nil
    desk.owner = b
    let retried = session.endComparison(.dismiss, desktop: desk)
    #expect(retried)
    #expect(desk.physical.frames[b] == home && desk.saved.hidden.isEmpty)
    #expect(session.pendingComparisonReturns.isEmpty)
  }

  @Test(arguments: [false, true])
  func restartedHiddenBorrowRetriesOnTheSelectedHostAfterAFailedRead(switched: Bool) throws {
    let desk = TabDesktop()
    var session = shownSession(desk)
    _ = try session.show(session.model.spaceOrder[1], raise: false, desktop: desk).get()
    session.model.adopt(c)
    _ = desk.routes.reconcile(listed: [a, c], alive: [a, b, c]) {
      $0 == a ? "bar" : nil
    }
    session.model.focus(c)
    try session.startComparison(focused: c, desktop: desk)
    let split = try session.selectComparison(a, desktop: desk)
    #expect(desk.physical.frames[a] == split.right)
    let snapshot = try JSONDecoder().decode(
      RecoveryState.self, from: JSONEncoder().encode(desk.saved))
    let record = try #require(snapshot.hidden.first { $0.window == key(a) })
    #expect(record.restore == home && record.parked != nil)
    var recovery = Recovery(snapshot)
    let setup = session.setup
    session = SpaceSession(model: session.model)
    session.setup = setup
    desk.physical.frameTimeouts.insert(a)
    _ = session.retryRecovery(&recovery, now: 0, settling: false, desktop: desk)
    #expect(recovery.leftover.hidden.map(\.window) == [key(a)])
    desk.physical.frameTimeouts.remove(a)
    let host = switched ? b : a
    if switched {
      desk.owner = b
      desk.physical.frames[b] = split.right
      let change = desk.routes.reconcile(listed: [b, c], alive: [a, b, c]) {
        $0 == b ? "bar" : nil
      }
      #expect(change.retargeted == [a])
      recovery.retarget(a, from: key(a), to: key(b))
    }
    _ = session.retryRecovery(&recovery, now: 5, settling: false, desktop: desk)
    #expect(desk.physical.frames[host] == record.parked)
    #expect(session.concealer.concealed[a]?.restore == home)
    #expect(recovery.leftover.hidden.isEmpty)
  }

  @Test(arguments: [false, true], [false, true])
  func lateBarProofPreservesARefusedCompareReturn(proof: Bool, ignored: Bool) throws {
    let desk = TabDesktop()
    var session = SpaceSession(model: SpaceModel(names: ["Work"]))
    desk.select(a)
    if !ignored { session.model.adopt(a, floating: true) }
    desk.owner = b
    let first = desk.routes.reconcile(listed: [b], alive: [a, b]) { _ in nil }
    #expect(first.delta.added == [b])
    session.model.adopt(b, floating: true)
    session.model.focus(b)
    session.setup.displaysChanged([display], model: session.model, saved: [:])
    let split = try session.startComparison(focused: b, desktop: desk)
    #expect(split.left != home && desk.physical.frames[b] == split.left)
    desk.physical.writes[b] = 0
    let dismissed = session.endComparison(.dismiss, desktop: desk)
    #expect(!dismissed && session.pendingComparisonReturns == [b])
    #expect(desk.saved.hidden.map(\.window) == [key(b)] && desk.saved.hidden.first?.restore == home)

    let delta = desk.routes.reconcile(listed: [b], alive: [a, b]) { _ in proof ? "bar" : nil }.delta
    let lostPane = delta.removed.contains(where: session.isComparing)
    var recovery = Recovery()
    session.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key)
    if lostPane {
      let interrupted = session.endComparison(.interrupted, desktop: desk)
      #expect(!interrupted)
    }
    #expect((session.model.spaceID(containing: a) == nil) == ignored)
    #expect(session.save(to: desk))
    let tile = proof ? a : b
    #expect(desk.routes.tile(for: b) == tile && desk.target(tile) == b)
    #expect(session.pendingComparisonReturns == [tile])
    #expect(desk.physical.frames[b] == split.left && desk.physical.frames[a] == home)
    #expect(desk.saved.hidden.map(\.window) == [key(b)] && desk.saved.hidden.first?.restore == home)
    desk.physical.writes[b] = nil
    let ended = session.endComparison(.interrupted, desktop: desk)
    #expect(ended)
    #expect(desk.physical.frames[b] == home && desk.physical.frames[a] == home)
    #expect(desk.physical.moved == [b, b])
    #expect(session.pendingComparisonReturns.isEmpty && desk.saved.hidden.isEmpty)
  }
}
