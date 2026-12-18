import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import BallastCore

private let finderTab1 = WindowID(pid: 10, number: 101)
private let finderTab2 = WindowID(pid: 10, number: 102)
private let editorA = WindowID(pid: 20, number: 201)
private let editorB = WindowID(pid: 20, number: 202)

@Suite struct WindowClassifierTests {
  private func candidate(_ id: WindowID, _ role: String?, _ subrole: String?) -> WindowCandidate {
    WindowCandidate(id: id, role: role, subrole: subrole)
  }

  @Test func managesStandardWindowsAndFloatingPanelsOfOtherApps() {
    for subrole in ["AXStandardWindow", "AXFloatingWindow"] {
      #expect(WindowClassifier.isManageable(candidate(editorA, "AXWindow", subrole), ownPID: 1))
    }
    for subrole in ["AXDialog", "AXSystemDialog", "AXUnknown", nil] {
      #expect(!WindowClassifier.isManageable(candidate(editorA, "AXWindow", subrole), ownPID: 1))
    }
    #expect(!WindowClassifier.isManageable(candidate(editorA, "AXSheet", nil), ownPID: 1))
    // Ballast's own panels are never managed, even standard ones.
    #expect(
      !WindowClassifier.isManageable(candidate(editorA, "AXWindow", "AXStandardWindow"), ownPID: 20)
    )
  }

  @Test func dialogsAttachAndPanelsFloatWhileSystemWindowsStayExcluded() {
    for subrole in ["AXDialog", "AXFloatingWindow"] {
      let decision = WindowClassifier.classify(candidate(editorA, "AXWindow", subrole), ownPID: 1)
      #expect(decision == (subrole == "AXDialog" ? .attached : .floating))
      #expect(
        WindowClassifier.classify(candidate(editorA, "AXWindow", subrole), ownPID: 20) == .excluded)
      #expect(
        WindowClassifier.classify(candidate(editorA, nil, subrole), ownPID: 1) == .unresolved)
    }
    for subrole in ["AXSystemDialog", "AXSystemFloatingWindow"] {
      #expect(
        WindowClassifier.classify(candidate(editorA, "AXWindow", subrole), ownPID: 1) == .excluded)
    }
    // AXUnknown can precede the real type.
    #expect(
      WindowClassifier.classify(candidate(editorA, "AXWindow", "AXUnknown"), ownPID: 1)
        == .unresolved)
    #expect(WindowClassifier.classify(candidate(editorA, "AXSheet", nil), ownPID: 1) == .excluded)
  }

  @Test func idleDiscoveryRefreshesBarsOnChangesDestructionAndEveryFourthPoll() {
    var discovery = WindowDiscovery<Int>()
    var known: [WindowID: Int] = [:]
    var requests = 0
    var hasTabs = false
    var buttons = [20, 21]
    func list(_ elements: [Int]) -> [Int] {
      requests += 1
      return elements
    }
    func poll(_ elements: [Int]) -> [WindowID: Int] {
      let found = discovery.windows(
        listed: list(elements), direct: nil, ownPID: 1, known: known,
        identify: { element in
          requests += 1
          return element == 1 ? editorA : editorB
        },
        candidate: { id, _ in
          requests += 2
          return candidate(id, "AXWindow", "AXStandardWindow")
        }, confirmed: { _, _ in true })
      known = Dictionary(uniqueKeysWithValues: found)
      return discovery.tabBars(
        for: known,
        elements: { element, _ in
          requests += 1
          return element == 10 ? buttons : Array(3...10)
        },
        string: { element, attribute in
          requests += 1
          if element >= 20 { return attribute == "AXRole" ? "AXRadioButton" : "AXTabButton" }
          return element == 10 && hasTabs ? "AXTabGroup" : "AXButton"
        }, belongs: { _, _ in true })
    }
    #expect(poll([1, 2]).isEmpty)
    #expect(requests == 25)
    requests = 0
    for _ in 0..<3 { #expect(poll([2, 1]).isEmpty) }
    #expect(requests == 9)  // One listing and two child lists per poll, no per-child reads.
    hasTabs = true
    #expect(poll([2]) == [editorB: 10])
    #expect(poll([1]) == [editorA: 10])
    hasTabs = false
    #expect(poll([1, 2]).isEmpty)
    hasTabs = true
    #expect(poll([1]) == [editorA: 10])
    requests = 0
    for _ in 0..<3 { #expect(poll([1]) == [editorA: 10]) }
    #expect(requests == 9)  // Listing, children and cached bar role, regardless of child count.
    buttons = [20]
    #expect(poll([1]).isEmpty)
    buttons = [20, 21]
    #expect(poll([1]) == [editorA: 10])
    hasTabs = false
    discovery.invalidateBars()
    #expect(poll([1]).isEmpty)
    hasTabs = true
    discovery.invalidateBars()
    #expect(poll([1]) == [editorA: 10])
    hasTabs = false
    // The same child no longer has a tab group role, without a destruction event.
    #expect(poll([1]).isEmpty)
  }

  @Test func unchangedStandaloneAcceptsOnlyAVerifiedBarlessHost() {
    var discovery = WindowDiscovery<Int>()
    var routes = NativeTabRouting<Int>(pid: editorA.pid)
    var children = [3, 4]
    func poll(_ listed: [Int], direct: Int? = nil) {
      let found = discovery.windows(
        listed: listed, direct: direct, ownPID: 1, identify: { $0 == 0 ? nil : editorA },
        candidate: { id, _ in candidate(id, "AXWindow", "AXStandardWindow") },
        confirmed: { _, _ in true })
      let bars = discovery.tabBars(
        for: Dictionary(found, uniquingKeysWith: { first, _ in first }),
        elements: { _, _ in children },
        string: { _, _ in kAXButtonRole }, belongs: { _, _ in true })
      _ = routes.reconcile(
        listed: found.map(\.0), alive: Set(found.map(\.0)),
        confirmedBarless: discovery.confirmedBarless
      ) { bars[$0] }
    }
    func check(_ element: Int = 1, host: WindowID = editorA) -> Bool {
      discovery.unchangedStandalone(host, element: element, routes: routes) { children }
    }
    poll([1])
    #expect(check())
    // Unknown host, replaced element, changed or unreadable children fall back.
    #expect(!check(1, host: editorB))
    #expect(!check(2))
    children = [3, 4, 5]
    #expect(!check())
    children = [3, 4]
    #expect(!discovery.unchangedStandalone(editorA, element: 1, routes: routes) { nil })
    let empty = NativeTabRouting<Int>(pid: editorA.pid)
    #expect(!discovery.unchangedStandalone(editorA, element: 1, routes: empty) { children })
    var grouped = empty
    _ = grouped.reconcile(listed: [editorA], alive: [editorA]) { _ in 10 }
    #expect(!discovery.unchangedStandalone(editorA, element: 1, routes: grouped) { children })
    poll([1, 2])
    #expect(!check())
    poll([1], direct: 0)
    #expect(discovery.awaiting && !check())
  }

  @Test(arguments: 0...4, [false, true])
  func silentFirstBarReleasesAfterSilentClose(quietPolls: Int, switched: Bool) {
    var discovery = WindowDiscovery<Int>()
    var known: [WindowID: Int] = [:]
    var routes = NativeTabRouting<Int>(pid: editorA.pid)
    var alive: Set<WindowID> = [editorA, editorB]
    func poll(_ host: Int, bar: Bool) {
      let found = discovery.windows(
        listed: [host], direct: nil, ownPID: 1, known: known,
        identify: { $0 == 1 ? editorA : editorB },
        candidate: { id, _ in candidate(id, "AXWindow", "AXStandardWindow") },
        confirmed: { _, _ in true })
      let windows = Dictionary(uniqueKeysWithValues: found)
      let bars = discovery.tabBars(
        for: windows, elements: { element, _ in element == 10 ? [20, 21] : [3, bar ? 10 : 4] },
        string: { element, key in
          if element == 10 { return kAXTabGroupRole }
          if element < 20 { return kAXButtonRole }
          return key == kAXRoleAttribute ? kAXRadioButtonRole : "AXTabButton"
        }, belongs: { _, window in window == host })
      let change = routes.reconcile(
        listed: found.map(\.0), alive: alive, confirmedBarless: discovery.confirmedBarless
      ) { bars[$0] }
      for closed in change.closed { known[closed] = nil }
      known.merge(windows) { _, new in new }
    }
    poll(1, bar: false)
    for _ in 0..<quietPolls { poll(1, bar: false) }
    poll(1, bar: true)
    let host = switched ? 2 : 1
    let survivor = switched ? editorB : editorA
    poll(host, bar: true)
    #expect(routes.tile(for: survivor) == editorA)
    #expect(routes.target(of: editorA) { $0 == survivor && $1 == 10 } == survivor)

    // A never-selected sibling disappears without changing the tracked count.
    let closed = switched ? editorA : editorB
    alive.remove(closed)
    if switched {
      #expect(routes.tile(for: editorA) == nil)
      for _ in 0..<WindowTracker.closureMisses { poll(host, bar: false) }
    }
    #expect(known[closed] == nil)
    poll(host, bar: false)
    #expect(!routes.isGrouped(editorA))
    #expect(routes.target(of: editorA) { _, _ in false } == survivor)
    var gap = routes
    _ = gap.reconcile(listed: nil, alive: nil) { _ in nil }
    #expect(gap.target(of: editorA) { _, _ in false } == survivor)

    let newTab = WindowID(pid: editorB.pid, number: 203)
    let opened = routes.reconcile(listed: [newTab], alive: [survivor, newTab]) { _ in 11 }
    #expect(opened.delta.detached[newTab] == editorA)
  }

  @Test func discoveryAwaitsUntilACreatedWindowResolves() {
    var discovery = WindowDiscovery<Int>()
    var subrole: String? = nil
    func pass(number: Bool = true, visible: Bool = true) -> [WindowID] {
      discovery.windows(
        listed: [], direct: number ? nil : 2, ownPID: 1, isPoll: false,
        identify: { _ in number ? editorB : nil },
        candidate: { id, _ in candidate(id, "AXWindow", subrole) },
        confirmed: { _, _ in visible }
      ).map(\.0)
    }
    #expect(pass(number: false).isEmpty)
    #expect(discovery.awaiting)
    #expect(pass().isEmpty)
    #expect(discovery.awaiting)
    subrole = "AXStandardWindow"
    #expect(pass(visible: false).isEmpty)
    #expect(discovery.awaiting)
    #expect(pass() == [editorB])
    #expect(!discovery.awaiting)
  }

  @Test func unprovenControlsRetryEvenWhenTheChildrenStayTheSame() {
    var discovery = WindowDiscovery<Int>()
    func probe(_ role: String?, buttons: [Int]) -> Int? {
      discovery.tabBars(
        for: [editorA: 1], elements: { element, _ in element == 1 ? [10] : buttons },
        string: { element, key in
          if element == 10 { return role }
          return key == kAXRoleAttribute ? kAXRadioButtonRole : "AXTabButton"
        }, belongs: { _, _ in true })[editorA]
    }
    #expect(probe(nil, buttons: []) == nil)
    #expect(probe("AXUnknown", buttons: []) == nil)
    #expect(probe(kAXTabGroupRole, buttons: [20]) == nil)
    #expect(probe(kAXTabGroupRole, buttons: [20, 21]) == 10)
  }

  @Test func onlyACompleteBarlessListingReleasesTheSurvivor() {
    var discovery = WindowDiscovery<Int>()
    var routes = NativeTabRouting<Int>(pid: editorA.pid)
    _ = routes.reconcile(listed: [editorA], alive: [editorA]) { _ in 10 }
    _ = routes.reconcile(listed: [editorB], alive: [editorA, editorB]) { _ in 10 }
    func poll(_ listed: [Int]?, children: [Int]?, role: String? = kAXButtonRole) {
      let found = discovery.windows(
        listed: listed, direct: 2, ownPID: 1, identify: { $0 == 2 ? editorB : nil },
        candidate: { id, _ in candidate(id, "AXWindow", "AXStandardWindow") },
        confirmed: { _, _ in true })
      let bars = discovery.tabBars(
        for: Dictionary(uniqueKeysWithValues: found),
        elements: { element, _ in element == 2 ? children : nil },
        string: { _, _ in role }, belongs: { _, _ in true })
      _ = routes.reconcile(
        listed: found.map(\.0), alive: [editorB], confirmedBarless: discovery.confirmedBarless
      ) { bars[$0] }
    }
    poll([2], children: [])
    #expect(routes.isGrouped(editorA))  // The missing sibling has not aged out.
    poll([2, 3], children: [])
    #expect(routes.isGrouped(editorA))
    poll(nil, children: [])
    #expect(routes.isGrouped(editorA))
    poll([], children: [])  // A focus event alone is not a listing.
    #expect(routes.isGrouped(editorA))
    poll([2], children: [4], role: nil)
    #expect(routes.isGrouped(editorA))
    poll([2], children: [4], role: kAXUnknownRole)
    #expect(routes.isGrouped(editorA))
    poll([2], children: [4], role: kAXTabGroupRole)
    #expect(routes.isGrouped(editorA))
    poll([2], children: nil)
    #expect(routes.target(of: editorA) { _, _ in false } == nil)
    #expect(routes.target(of: editorA) { _, _ in true } == editorB)

    poll([2], children: [4])
    #expect(!routes.isGrouped(editorA))
    var requests = 0
    for _ in 0..<2 {
      let target = routes.target(of: editorA) { _, _ in
        requests += 1
        return false
      }
      #expect(target == editorB)
      _ = routes.reconcile(listed: nil, alive: nil) { _ in nil }
    }
    #expect(requests == 0)
  }

  @Test func unknownTypesRetryAndReusedNumbersKeepTheNewElement() {
    var discovery = WindowDiscovery<Int>()
    var known: [WindowID: Int] = [:]
    func poll(_ element: Int, _ type: String) {
      let found = discovery.windows(
        listed: [element], direct: nil, ownPID: 1, known: known,
        identify: { _ in editorA },
        candidate: { id, _ in candidate(id, "AXWindow", type) }, confirmed: { _, _ in true })
      known = Dictionary(uniqueKeysWithValues: found)
    }
    poll(1, "AXUnknown")
    #expect(known.isEmpty)
    poll(1, "AXStandardWindow")
    #expect(known[editorA] == 1)
    poll(2, "AXStandardWindow")
    #expect(known[editorA] == 2)
  }

  @Test func discoveryPassesAttachedWindowsThrough() {
    var discovery = WindowDiscovery<Int>()
    let found = discovery.windows(
      listed: [1], direct: nil, ownPID: 1, identify: { _ in editorA },
      candidate: { id, _ in candidate(id, "AXWindow", "AXDialog") }, confirmed: { _, _ in true })
    #expect(found.map(\.0) == [editorA])
  }

  @Test func incompleteListingCanOnlyRetainMatchingDirectEvidence() {
    var discovery = WindowDiscovery<Int>()
    func discover(
      _ listed: [Int], direct: Int? = nil, role: String? = "AXWindow",
      subrole: String? = "AXStandardWindow"
    ) -> [Int] {
      discovery.windows(
        listed: listed, direct: direct, ownPID: 1, identify: { _ in editorA },
        candidate: { id, _ in candidate(id, role, subrole) }, confirmed: { _, _ in true }
      ).map(\.1)
    }
    #expect(discover([1], direct: 1, role: nil).isEmpty)
    #expect(discover([1], subrole: nil).isEmpty)
    #expect(discovery.listing == .partial)
    #expect(discover([1], subrole: "AXUnknown").isEmpty)
    #expect(discovery.listing == .partial)
    #expect(discover([]) == [1])
    #expect(discover([2], subrole: nil).isEmpty)
    #expect(discover([]).isEmpty)
    #expect(discover([], direct: 3, role: nil, subrole: "AXSystemFloatingWindow").isEmpty)
    #expect(discover([]).isEmpty)
    #expect(discover([], direct: 4, role: "AXSheet", subrole: nil).isEmpty)
    #expect(discover([]).isEmpty)
    #expect(discover([], direct: 5, role: "AXUnknown", subrole: "AXSystemDialog").isEmpty)
    #expect(discover([]).isEmpty)
    #expect(discover([], direct: 6, role: "AXSheet", subrole: "AXUnknown").isEmpty)
    #expect(discover([]).isEmpty)
  }

  @Test(arguments: [true, false])
  func earlyWindowTypeResolvesWithoutAnotherEvent(unknownRole: Bool) throws {
    var discovery = WindowDiscovery<Int>()
    var tracker = WindowTracker()
    var session = SpaceSession(model: SpaceModel(names: ["One", "Two"]))
    var recovery = Recovery()
    session.model.focusSpace(session.model.spaceOrder[1])
    session.model.adopt(editorA)
    func observe(direct: Int? = nil, numbered: Bool = true, ready: Bool = false, poll: Bool) {
      let windows = discovery.windows(
        listed: [1], direct: direct, ownPID: 1, isPoll: poll,
        identify: { $0 == 1 ? editorA : numbered ? editorB : nil },
        candidate: { id, _ in
          let pending = id == editorB && !ready
          return candidate(
            id, pending && unknownRole ? "AXUnknown" : "AXWindow",
            pending && !unknownRole ? "AXUnknown" : "AXStandardWindow")
        }, confirmed: { _, _ in true })
      let delta = tracker.reconcile(
        pid: editorA.pid, listed: windows.map(\.0), alive: [editorA, editorB])
      session.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: { _ in nil })
    }

    observe(direct: 2, numbered: false, poll: false)
    observe(numbered: false, poll: false)
    observe(poll: true)
    #expect(session.model.spaceID(containing: editorB) == nil)
    observe(ready: true, poll: true)
    observe(ready: true, poll: true)
    let space = try #require(session.model.space(session.model.focusedSpace))
    #expect(space.windows == [editorA, editorB])
    let input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), windows: space.windows,
      floating: space.floating)
    let tiles = StackLayout.arrange(input).tiles
    try #require(tiles.map(\.window) == [editorA, editorB])
    #expect(!tiles[0].frame.intersects(tiles[1].frame))
  }

  @Test func missingNumbersDoNotAuthorizeOrReviveStaleReferences() {
    var discovery = WindowDiscovery<Int>()
    func discover(_ number: WindowID?, direct: Int? = nil, listed: [Int] = []) -> [Int] {
      discovery.windows(
        listed: listed, direct: direct, ownPID: 1, identify: { _ in number },
        candidate: { id, _ in candidate(id, "AXWindow", "AXStandardWindow") },
        confirmed: { _, _ in true }
      ).map(\.1)
    }
    #expect(discover(nil, direct: 1, listed: [1]).isEmpty)
    #expect(discover(editorA) == [1])
    #expect(discover(nil).isEmpty)
    #expect(discover(editorB).isEmpty)
    #expect(discover(editorA).isEmpty)

    #expect(discover(editorA, direct: 2) == [2])
    #expect(discover(nil).isEmpty)
    #expect(discover(editorA, listed: [3]) == [3])
    #expect(discover(editorA).isEmpty)

    discovery.remember(4)
    #expect(discover(nil).isEmpty)
    #expect(discover(nil).isEmpty)
    #expect(discover(editorA).isEmpty)
  }

  @Test func deferredArrivalsStayBoundedAndDoNotDisplaceKnownPeers() {
    var discovery = WindowDiscovery<Int>()
    func discover() -> [Int] {
      discovery.windows(
        listed: [], direct: nil, ownPID: 1,
        identify: { WindowID(pid: editorA.pid, number: $0) },
        candidate: { id, _ in candidate(id, "AXWindow", "AXStandardWindow") },
        confirmed: { _, _ in true }
      ).map(\.1)
    }
    discovery.remember(1)
    #expect(discover() == [1])
    for element in 2...100 { discovery.remember(element) }
    discovery.remember(100)
    let recovered = discover()
    #expect(recovered.first == 1 && !recovered.contains(2))
    #expect(recovered.last == 100 && recovered == Array(Set(recovered)).sorted())
  }

  @Test func directEvidenceNeverOverridesAListingOrReusesAnOldIdentity() {
    var discovery = WindowDiscovery<Int>()
    var identity = editorA
    func discover(_ listed: [Int], direct: Int?, visible: Bool = true) -> [WindowID] {
      discovery.windows(
        listed: listed, direct: direct, ownPID: 1, identify: { _ in identity },
        candidate: { id, element in
          candidate(id, "AXWindow", element == 2 ? "AXSystemDialog" : "AXStandardWindow")
        }, confirmed: { _, _ in visible }
      ).map(\.0)
    }
    #expect(discover([], direct: 1, visible: false).isEmpty)
    #expect(discover([], direct: 1) == [editorA])
    #expect(discover([2], direct: 1).isEmpty)
    #expect(discover([], direct: nil).isEmpty)
    #expect(discover([], direct: 1) == [editorA])
    identity = editorB
    #expect(discover([], direct: nil).isEmpty)
    identity = editorA
    #expect(discover([], direct: nil).isEmpty)
    #expect(discover([1], direct: 1) == [editorA])
    #expect(discover([], direct: nil) == [editorA])
    #expect(discover([3], direct: nil) == [editorA])
    #expect(discover([], direct: nil).isEmpty)
    #expect(discover([], direct: 1, visible: false).isEmpty)
    #expect(discover([2], direct: nil).isEmpty)
    #expect(discover([], direct: nil).isEmpty)
    #expect(discover([], direct: 1) == [editorA])
    #expect(discover([], direct: 2).isEmpty)
    #expect(discover([], direct: nil).isEmpty)
  }
}

@Suite struct WindowTrackerTests {
  @Test func missingProcessIdentifierResolvesWhenTheAppOwnsAWindow() throws {
    let application = 42
    let owner = WindowID(pid: 123, number: 77)
    let other = WindowID(pid: 321, number: 78)
    let running = [owner.pid: application, other.pid: 43]
    func resolve(_ windows: Set<WindowID>?) -> Int32? {
      WindowTracker.ownerPID(reported: -1, windows: windows) { running[$0] == application }
    }
    #expect(resolve(nil) == nil)
    #expect(resolve([other]) == nil)
    let pid = try #require(resolve([other, owner]))
    #expect(pid == owner.pid)
    var tracker = WindowTracker()
    var session = SpaceSession(model: SpaceModel(names: ["One", "Two"]))
    var recovery = Recovery()
    let none: (WindowID) -> WindowKey? = { _ in nil }
    session.apply(
      tracker.reconcile(pid: pid, listed: [owner], alive: [owner, other]),
      decisions: [:], fixed: [], recovery: &recovery, key: none)
    session.model.move(owner, to: session.model.spaceOrder[1])
    session.apply(
      tracker.reconcile(pid: pid, listed: [owner], alive: [owner, other]),
      decisions: [:], fixed: [], recovery: &recovery, key: none)
    #expect(session.model.spaces.map(\.windows) == [[], [owner]])
  }

  @Test func missedNotificationsReconcileWithoutDuplicates() {
    var tracker = WindowTracker()
    var session = SpaceSession(model: SpaceModel(names: ["One"]))
    var recovery = Recovery()
    let alive: Set = [editorA, editorB]
    // A created notification was missed; the periodic pass finds both windows once.
    session.apply(
      tracker.reconcile(pid: 20, listed: [editorA, editorB], alive: alive),
      decisions: [:], fixed: [], recovery: &recovery, key: { _ in nil })
    // A late notification and further passes change nothing.
    for _ in 0..<3 {
      #expect(
        tracker.reconcile(pid: 20, listed: [editorB, editorA, editorA], alive: alive).isEmpty)
    }
    #expect(session.model.space(session.model.spaceOrder[0])?.windows == [editorA, editorB])
  }

  @Test func sameTitledWindowsAreDistinctByIdentity() {
    var tracker = WindowTracker()
    let delta = tracker.reconcile(pid: 20, listed: [editorA, editorB], alive: [editorA, editorB])
    #expect(delta.added == [editorA, editorB])
    #expect(tracker.windows == [editorA, editorB])
  }

  @Test func transientDisappearanceIsNotClosure() {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 10, listed: [finderTab1, finderTab2], alive: [finderTab1, finderTab2])
    // Switching tabs drops tab 2 from Accessibility while the window server still has it.
    let away = tracker.reconcile(pid: 10, listed: [finderTab1], alive: [finderTab1, finderTab2])
    #expect(away.listingChanged && away.removed.isEmpty)
    for _ in 0..<5 {
      #expect(
        tracker.reconcile(pid: 10, listed: [finderTab1], alive: [finderTab1, finderTab2]).isEmpty)
    }
    #expect(tracker.windows == [finderTab1, finderTab2])
    #expect(tracker.listed == [finderTab1])
    // One pass missing from both, then back: still the same window, never re-added.
    #expect(tracker.reconcile(pid: 10, listed: [finderTab1], alive: [finderTab1]).isEmpty)
    let back = tracker.reconcile(
      pid: 10, listed: [finderTab1, finderTab2], alive: [finderTab1, finderTab2])
    #expect(back.listingChanged && back.added.isEmpty)
    #expect(tracker.listed == [finderTab1, finderTab2])
  }

  @Test func onlyContinuousConfirmedOrderOutExpiresAWindow() {
    var tracker = WindowTracker()
    let live: Set = [editorA, editorB]
    tracker.reconcile(pid: 20, listed: [editorA, editorB], alive: live)
    func poll(_ time: Double, orderedOut: Bool, listing: WindowListing = .complete) -> WindowDelta {
      tracker.reconcile(
        pid: 20, listed: [], alive: live, listing: listing, now: time,
        orderedOut: { $0 == editorA && orderedOut })
    }
    let limit = WindowTracker.unlistedTimeout
    _ = poll(0, orderedOut: true)
    // Neither switching desktops nor a partial listing proves continuous closure.
    #expect(poll(limit, orderedOut: false).removed.isEmpty)
    #expect(poll(limit + 1, orderedOut: true).removed.isEmpty)
    #expect(poll(2 * limit + 1, orderedOut: true, listing: .partial).removed.isEmpty)
    #expect(poll(3 * limit, orderedOut: true).removed.isEmpty)
    #expect(poll(4 * limit, orderedOut: true, listing: .failed).isEmpty)
    #expect(poll(4 * limit, orderedOut: true).removed == [editorA])
    #expect(tracker.windows == [editorB])
  }

  @Test(arguments: [AXError.failure, .noValue, .attributeUnsupported, .notImplemented])
  func failedAXWindowsKeepsBothPeersAndStillDiscoversFirstFocus(error: AXError) {
    let gate = OwnerGate(clock: { 0 })
    var discovery = WindowDiscovery<Int>()
    var routes = NativeTabRouting<Int>(pid: editorA.pid)
    func poll(_ result: AXError, focus: Int?) -> WindowDelta {
      let (_, elements): (AXError, [Int]?) = gate.windowList(editorA.pid) { value in
        if result == .success { value = [1, 2] as NSArray }
        return result
      }
      let found = discovery.windows(
        listed: elements, direct: focus, ownPID: 1, identify: { $0 == 1 ? editorA : editorB },
        candidate: { id, _ in
          WindowCandidate(id: id, role: "AXWindow", subrole: "AXStandardWindow")
        }, confirmed: { _, element in element == focus })
      return routes.reconcile(
        listed: found.map(\.0), alive: [], afterPause: true, listing: discovery.listing
      ) { _ in nil }.delta
    }

    #expect(poll(error, focus: 1).added == [editorA])
    #expect(poll(.success, focus: nil).added == [editorB])
    for focus: Int? in [1, nil] {
      #expect(poll(error, focus: focus) == WindowDelta())
      #expect(Set(routes.listed) == [editorA, editorB])
      #expect(discovery.listing == .failed && gate.isAvailable(editorA.pid))
    }
  }

  @Test func closesAfterConsecutiveMissesFromTheWindowServer() {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 10, listed: [finderTab1, finderTab2], alive: [finderTab1, finderTab2])
    let first = tracker.reconcile(pid: 10, listed: [finderTab1], alive: [finderTab1])
    #expect(first.listingChanged && first.removed.isEmpty)
    let confirmed = tracker.reconcile(pid: 10, listed: [finderTab1], alive: [finderTab1])
    #expect(!confirmed.listingChanged && confirmed.removed == [finderTab2])
    #expect(tracker.windows == [finderTab1])
    // An unreadable window list never counts as a miss.
    tracker.reconcile(pid: 10, listed: [finderTab1, finderTab2], alive: [finderTab1, finderTab2])
    for _ in 0..<5 {
      #expect(tracker.reconcile(pid: 10, listed: [finderTab1], alive: nil).removed.isEmpty)
    }
    #expect(tracker.windows == [finderTab1, finderTab2])
  }

  @Test(arguments: [false, true])
  func remainingTileFillsTheGapOnCloseOrQuit(quit: Bool) throws {
    var finder = NativeTabRouting<String>(pid: 10)
    var editor = NativeTabRouting<String>(pid: 20)
    var session = SpaceSession(model: SpaceModel(names: ["One"]))
    var recovery = Recovery()
    let none: (WindowID) -> WindowKey? = { _ in nil }
    session.apply(
      finder.reconcile(listed: [finderTab1], alive: nil) { _ in nil }.delta,
      decisions: [:], fixed: [], recovery: &recovery, key: none)
    session.apply(
      editor.reconcile(listed: [editorA], alive: nil) { _ in nil }.delta,
      decisions: [:], fixed: [], recovery: &recovery, key: none)
    let change: WindowDelta
    if quit {
      change = editor.terminate()
    } else {
      change = editor.reconcile(listed: [], alive: [finderTab1, editorA]) { _ in nil }.delta
    }
    try #require(change.listingChanged)
    session.apply(change, decisions: [:], fixed: [], recovery: &recovery, key: none)
    let space = try #require(session.model.space(session.model.focusedSpace))
    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let listed = space.windows.filter { finder.listed.contains($0) || editor.listed.contains($0) }
    let input = LayoutInput(bounds: bounds, windows: listed)
    #expect(StackLayout.arrange(input).tiles == [WindowFrame(finderTab1, bounds)])
  }

  @Test func unresponsiveAppNeverLosesWindows() {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 20, listed: [editorA], alive: [editorA])
    for _ in 0..<5 { #expect(tracker.reconcile(pid: 20, listed: nil, alive: []).isEmpty) }
    #expect(tracker.windows == [editorA])
  }

  /// A listing in which one window's details timed out is no answer at all: the window that
  /// would be missing is neither unlisted nor closed, and the next listing after the cooldown
  /// is taken whole.
  @Test func partlyAnsweredListingIsNoAnswer() {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var stalled: Set<WindowID> = []
    var requests = 0
    /// The list, then each window's role, as discovery reads them.
    func listing() -> [WindowID]? {
      gate.complete(20) {
        [editorA, editorB].filter { id in
          let role = gate.ask(20) { () -> Result<String, FrameError> in
            requests += 1
            return stalled.contains(id) ? .failure(.unresponsive) : .success("AXWindow")
          }
          return (try? role.get()) != nil
        }
      }
    }
    var tracker = WindowTracker()
    tracker.reconcile(pid: 20, listed: listing(), alive: [editorA, editorB])
    stalled = [editorB]
    #expect(listing() == nil)
    #expect(tracker.reconcile(pid: 20, listed: listing(), alive: []).isEmpty)
    #expect(tracker.listed == [editorA, editorB] && tracker.windows == [editorA, editorB])
    #expect(requests == 4)  // two answers, one timeout, then nothing while cooling down
    stalled = []
    now = OwnerGate.cooldown
    #expect(listing() == [editorA, editorB])
  }

  @Test func otherAppsWindowsAreUntouched() {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 10, listed: [finderTab1], alive: [])
    for _ in 0..<3 { tracker.reconcile(pid: 20, listed: [], alive: []) }
    #expect(tracker.windows == [finderTab1])
  }

  @Test func quittingRemovesEveryWindowOfTheApp() {
    var finder = NativeTabRouting<String>(pid: 10)
    var editor = NativeTabRouting<String>(pid: 20)
    var session = SpaceSession(model: SpaceModel(names: ["One"]))
    var recovery = Recovery()
    let none: (WindowID) -> WindowKey? = { _ in nil }
    session.apply(
      finder.reconcile(listed: [finderTab1], alive: [finderTab1]) { _ in nil }.delta,
      decisions: [:], fixed: [], recovery: &recovery, key: none)
    let both = [editorA, editorB]
    session.apply(
      editor.reconcile(listed: both, alive: Set(both)) { _ in nil }.delta,
      decisions: [:], fixed: [], recovery: &recovery, key: none)
    let delta = editor.terminate()
    #expect(delta.removed == [editorA, editorB])
    session.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: none)
    #expect(session.model.space(session.model.spaceOrder[0])?.windows == [finderTab1])
    #expect(editor.terminate().isEmpty)
  }
}

/// An app that keeps minimized windows in its Accessibility list: [A, B] throughout.
@Suite struct MinimizeReflowTests {
  private let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)

  /// What the observer's pass does: arrange the Space's windows that can take part, then
  /// note the arrangement.
  private func pass(
    _ model: SpaceModel, _ space: SpaceID, minimized: Set<WindowID>, _ reflow: inout MinimizeReflow,
    state: SpaceLayoutState = SpaceLayoutState()
  ) -> Arrangement {
    let members = model.space(space)!.windows.filter { !minimized.contains($0) }
    reflow.arranged(space, members)
    return state.arrange(
      LayoutInput(bounds: bounds, windows: members), focus: model.space(space)!.lastFocus,
      recency: model.space(space)!.recency)
  }

  // #expect cannot call a mutating method on its argument.
  private func note(
    _ reflow: inout MinimizeReflow, _ window: WindowID, in space: SpaceID, eligible: Bool,
    shown: Bool, settling: Bool
  ) -> Bool {
    reflow.note(window, in: space, eligible: eligible, shown: shown, settling: settling)
  }

  private func take(_ reflow: inout MinimizeReflow, settling: Bool) -> Set<SpaceID> {
    reflow.take(settling: settling)
  }

  @Test func minimizeAndRestoreReflowWithoutAListingChange() {
    var tracker = WindowTracker()
    var session = SpaceSession(model: SpaceModel(names: ["One"]))
    var recovery = Recovery()
    let space = session.model.focusedSpace
    session.apply(
      tracker.reconcile(pid: 20, listed: [editorA, editorB], alive: [editorA, editorB]),
      decisions: [:], fixed: [], recovery: &recovery, key: { _ in nil })
    var reflow = MinimizeReflow()
    let before = pass(session.model, space, minimized: [], &reflow)
    #expect(before.tiles.map(\.window) == [editorA, editorB])

    // Minimize B: the listing stays [A, B], so only the window's state asks for a pass.
    #expect(tracker.reconcile(pid: 20, listed: [editorA, editorB], alive: [editorA]).isEmpty)
    #expect(note(&reflow, editorB, in: space, eligible: false, shown: true, settling: false))
    // The duplicate notification joins the scheduled reflow.
    #expect(!note(&reflow, editorB, in: space, eligible: false, shown: true, settling: false))
    #expect(take(&reflow, settling: false) == [space])
    let gap = pass(session.model, space, minimized: [editorB], &reflow)
    #expect(gap.tiles == [WindowFrame(editorA, bounds)])
    // A late repeat after the pass changes nothing.
    #expect(!note(&reflow, editorB, in: space, eligible: false, shown: true, settling: false))

    // Restore B: A and B resume their ordered frames, with no close or reopen.
    #expect(tracker.reconcile(pid: 20, listed: [editorA, editorB], alive: [editorA]).isEmpty)
    #expect(note(&reflow, editorB, in: space, eligible: true, shown: true, settling: false))
    #expect(!note(&reflow, editorB, in: space, eligible: true, shown: true, settling: false))
    #expect(take(&reflow, settling: false) == [space])
    #expect(pass(session.model, space, minimized: [], &reflow) == before)
    #expect(session.model.space(space)?.windows == [editorA, editorB])
    #expect(tracker.windows == [editorA, editorB])
  }

  @Test func aWindowRestoredOnAHiddenSpaceIsHiddenAgain() {
    let model = SpaceModel(names: ["One", "Two"])
    let hidden = model.spaceOrder[1]
    var reflow = MinimizeReflow()
    // Minimizing a window of a hidden Space changes nothing on screen.
    #expect(!note(&reflow, editorB, in: hidden, eligible: false, shown: false, settling: false))
    #expect(reflow.pending.isEmpty)
    // Back on screen: one reflow, which hides it again (the observer's showShownSpaces).
    #expect(note(&reflow, editorB, in: hidden, eligible: true, shown: false, settling: false))
    #expect(take(&reflow, settling: false) == [hidden])
  }

  @Test func whileDisplaysSettleThePlacementPassArrangesInstead() {
    let space = SpaceModel(names: ["One"]).focusedSpace
    var reflow = MinimizeReflow()
    // B was minimized at the last arrangement.
    reflow.arranged(space, [editorA])
    // A restore during settling asks for nothing: the pass after settling arranges it all.
    #expect(!note(&reflow, editorB, in: space, eligible: true, shown: true, settling: true))
    #expect(reflow.pending.isEmpty)
    // Settling that starts after scheduling drops the reflow, leaving the placement pass.
    #expect(note(&reflow, editorB, in: space, eligible: true, shown: true, settling: false))
    #expect(take(&reflow, settling: true).isEmpty)
    #expect(reflow.pending.isEmpty)
    // The next change schedules again.
    #expect(note(&reflow, editorA, in: space, eligible: false, shown: true, settling: false))
  }

  @Test(arguments: [LayoutName.monocle, .scrolling])
  func theFocusedTileLeavingAndReturningKeepsTheLayout(layout: LayoutName) {
    var model = SpaceModel(names: ["One"])
    let space = model.focusedSpace
    model.adopt(editorA)
    model.adopt(editorB)
    model.focus(editorA)
    model.focus(editorB)
    let state = SpaceLayoutState(layout: layout)
    var reflow = MinimizeReflow()
    let before = pass(model, space, minimized: [], &reflow, state: state)
    #expect(before.tiles.map(\.window).contains(editorB))
    // The focused B goes away: A, focused before it, shows in its place.
    #expect(note(&reflow, editorB, in: space, eligible: false, shown: true, settling: false))
    _ = reflow.take(settling: false)
    let away = pass(model, space, minimized: [editorB], &reflow, state: state)
    #expect(away.tiles.map(\.window) == [editorA] && away.overflow.isEmpty)
    // B comes back still focused, as it was.
    #expect(note(&reflow, editorB, in: space, eligible: true, shown: true, settling: false))
    _ = reflow.take(settling: false)
    #expect(pass(model, space, minimized: [], &reflow, state: state) == before)
  }
}

@Suite struct AccessGateTests {
  @Test func deniedPermissionNeverObserves() {
    var gate = AccessGate()
    #expect(gate.update(trusted: false) == false)
    #expect(!gate.isObserving)
    #expect(gate.state == .needsPermission)
  }

  @Test func trustedLaunchStartsObservationOnlyOnce() {
    var gate = AccessGate()
    #expect(gate.update(trusted: true) == true)
    #expect(gate.state == .running)
    #expect(gate.isObserving)
    #expect(gate.update(trusted: true) == false)
  }

  @Test func grantingPermissionAfterLaunchStartsObservation() {
    var gate = AccessGate()
    #expect(gate.update(trusted: false) == false)
    #expect(gate.update(trusted: true) == true)
    #expect(gate.isObserving)
  }

  @Test func revocationStopsOnceAndRestoringPermissionRestartsAutomatically() {
    var gate = AccessGate()
    #expect(gate.update(trusted: true) == true)
    #expect(gate.update(trusted: false) == true)
    #expect(gate.state == .suspended)
    #expect(!gate.isObserving)
    #expect(gate.update(trusted: false) == false)
    #expect(gate.state == .suspended)
    #expect(gate.update(trusted: true) == true)
    #expect(gate.isObserving)
  }

  @Test func alreadyAuthorizedNeverPromptsAndOffersNoGrant() {
    var gate = AccessGate()
    #expect(gate.update(trusted: true) == true)
    #expect(gate.grant() == nil)
    #expect(!gate.prompted)
    #expect(gate.guidance.action == nil)
  }

  @Test func deferredLaunchNeverPromptsUntilGrantIsChosen() {
    var gate = AccessGate()
    for _ in 0..<5 { #expect(gate.update(trusted: false) == false) }
    #expect(!gate.prompted)
    #expect(gate.guidance.action == "Grant Accessibility…")
    #expect(gate.grant() == .systemPrompt)
  }

  @Test func deniedPromptIsNeverRepeatedAndRoutesToSettings() {
    var gate = AccessGate()
    #expect(gate.grant() == .systemPrompt)
    #expect(gate.update(trusted: false) == false)
    #expect(gate.state == .needsPermission)
    #expect(gate.guidance.action == "Open System Settings…")
    for _ in 0..<3 { #expect(gate.grant() == .systemSettings) }
  }

  @Test func laterGrantStartsOnceAndClearsTheGuide() {
    var gate = AccessGate()
    #expect(gate.grant() == .systemPrompt)
    #expect(gate.update(trusted: false) == false)
    #expect(gate.update(trusted: true) == true)
    // Later polls start nothing more: one observation session, no duplicate observers.
    for _ in 0..<3 { #expect(gate.update(trusted: true) == false) }
    #expect(gate.guidance.action == nil)
    #expect(gate.grant() == nil)
  }

  @Test func revocationRoutesToSettingsWithoutPromptingAndExplainsRecovery() {
    var gate = AccessGate()
    #expect(gate.update(trusted: true) == true)
    #expect(gate.update(trusted: false) == true)
    #expect(gate.grant() == .systemSettings)
    #expect(!gate.prompted)
    #expect(gate.guidance.action == "Open System Settings…")
    #expect(gate.guidance != AccessGate().guidance)
    #expect(gate.update(trusted: true) == true)
    #expect(gate.guidance.action == nil)
  }

  @Test func theTrustWatchIsSlowAndTolerantButSettlesAListChangeWithinTwoSeconds() {
    let timer = TrustWatch.scheduleFallback { Issue.record("Unexpected trust check") }
    defer { CFRunLoopTimerInvalidate(timer) }
    #expect(CFRunLoopTimerGetInterval(timer) == TrustWatch.fallback && TrustWatch.fallback == 10)
    #expect(CFRunLoopTimerGetTolerance(timer) > 0)
    #expect(CFRunLoopContainsTimer(CFRunLoopGetMain(), timer, .commonModes))
    #expect(TrustWatch.settle < 2)
  }
}

@Suite struct BatchedWindowCandidateTests {
  private func read(
    _ gate: OwnerGate, _ answer: [Any]?, _ error: AXError = .success,
    individually: [String: String] = [:], asked: inout [String]
  ) -> WindowCandidate {
    gate.windowCandidate(
      editorA,
      copy: { names, options, out in
        #expect(names as? [String] == [kAXRoleAttribute, kAXSubroleAttribute])
        #expect(options.contains(.stopOnError))
        out = answer.map { $0 as CFArray }
        return error
      },
      attribute: {
        asked.append($0)
        return individually[$0]
      })
  }

  @Test func oneBatchedRequestReadsBoth() {
    var asked: [String] = []
    let result = read(OwnerGate(clock: { 0 }), ["AXWindow", "AXStandardWindow"], asked: &asked)
    #expect(result == WindowCandidate(id: editorA, role: "AXWindow", subrole: "AXStandardWindow"))
    #expect(asked.isEmpty)
  }

  @Test func aFieldTheBatchMissedIsReadAgainAlone() {
    var asked: [String] = []
    let result = read(
      OwnerGate(clock: { 0 }), ["AXWindow", NSNull()], .attributeUnsupported,
      individually: ["AXSubrole": "AXDialog"], asked: &asked)
    #expect(result == WindowCandidate(id: editorA, role: "AXWindow", subrole: "AXDialog"))
    #expect(asked == ["AXSubrole"])
  }

  @Test func unsupportedOrMalformedBatchFallsBackPreservingPartialAnswers() {
    var asked: [String] = []
    let result = read(
      OwnerGate(clock: { 0 }), ["a", "b", "c"], .illegalArgument,
      individually: ["AXRole": "AXWindow"], asked: &asked)
    #expect(result == WindowCandidate(id: editorA, role: "AXWindow", subrole: nil))
    #expect(asked == ["AXRole", "AXSubrole"])
  }

  @Test func theSameElementCanLoseItsSubroleAndRecoverWithoutAnEvent() {
    let gate = OwnerGate(clock: { 0 })
    var asked: [String] = []
    for subrole in ["AXStandardWindow", nil, "AXUnknown", "AXDialog"] {
      let values = ["AXWindow"] + [subrole].compactMap { $0 }
      let window = read(gate, values, asked: &asked)
      #expect(window.subrole == subrole)
    }
    #expect(asked == [kAXSubroleAttribute])
  }

  @Test func timeoutCoolsTheOwnerWithoutFallbackAndBlocksTheNextRead() {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var asked: [String] = []
    let result = gate.windowCandidate(
      editorA,
      copy: { _, _, _ in
        now += 1
        return .cannotComplete
      },
      attribute: {
        asked.append($0)
        return "x"
      })
    #expect(result == WindowCandidate(id: editorA, role: nil, subrole: nil))
    #expect(asked.isEmpty && !gate.isAvailable(20))
    var copies = 0
    _ = gate.windowCandidate(
      editorA,
      copy: { _, _, _ in
        copies += 1
        return .success
      }, attribute: { _ in "x" })
    #expect(copies == 0)
  }
}
