import BallastCore
import Testing

private func window(_ number: Int, pid: Int32 = 10) -> WindowID {
  WindowID(pid: pid, number: number)
}

/// Feed the tracker and tab resolver the same app listing.
private struct Harness {
  var tracker = WindowTracker()
  var tabs = NativeTabGroups<String>(pid: 10)
  var bars: [WindowID: String] = [:]

  /// `alive` defaults to everything tracked, so unlisted windows stay open.
  mutating func step(
    _ listed: [WindowID]?, alive: Set<WindowID>? = nil, replaced: Set<WindowID> = []
  ) {
    tracker.reconcile(
      pid: 10, listed: listed, alive: alive ?? tracker.windows.union(listed ?? []),
      replaced: replaced)
    tabs.reconcile(listed: listed, tracker: tracker) { [bars] in bars[$0] }
  }
}

@Suite struct NativeTabGroupsTests {
  private let a = window(100)
  private let b = window(101)
  private let c = window(102)

  @Test func firstClaimantSeedsAndRepeatedSwitchesKeepOneGroup() throws {
    var h = Harness()
    h.bars = [a: "bar", b: "bar"]
    h.step([a])
    let group = try #require(h.tabs.group(of: a))
    #expect(group.members == [a])
    #expect(group.active == a)
    for active in [b, a, b] {
      h.step([active])
      let now = try #require(h.tabs.group(of: active))
      #expect(now.id == group.id)
      #expect(now.members == [a, b])
      #expect(now.active == active)
    }
  }

  @Test func gapsAndMissingListingsLeaveNoActiveTarget() throws {
    var h = Harness()
    h.bars = [a: "bar", b: "bar"]
    h.step([a])
    h.step([b])
    let id = try #require(h.tabs.group(of: a)).id
    for gap: [WindowID]? in [[], nil] {
      h.step(gap)
      let group = try #require(h.tabs.group(of: a))
      #expect(group.id == id)
      #expect(group.members == [a, b])
      #expect(group.active == nil)
    }
    h.step([a])
    #expect(h.tabs.group(of: a)?.active == a)
    #expect(h.tabs.group(of: a)?.id == id)
  }

  @Test func windowsWithoutEvidenceStayIndependent() {
    var h = Harness()
    h.bars = [a: "bar"]
    h.step([a, b, c])  // b and c are identical lookalikes with no bar
    #expect(h.tabs.group(of: b) == nil)
    #expect(h.tabs.group(of: c) == nil)
    h.bars[window(0)] = "bar"
    h.bars[window(-1)] = "bar"
    h.step([window(0), window(-1)])
    #expect(h.tabs.group(of: window(0)) == nil)
    #expect(h.tabs.group(of: window(-1)) == nil)
  }

  @Test func distinctBarsInOneProcessMakeSeparateGroups() throws {
    var h = Harness()
    h.bars = [a: "one", b: "two"]
    h.step([a, b])
    let first = try #require(h.tabs.group(of: a))
    let second = try #require(h.tabs.group(of: b))
    #expect(first.id != second.id)
    #expect(first.members == [a])
    #expect(second.members == [b])
  }

  @Test func windowsClaimingTheSameBarTogetherGetNoWinner() throws {
    var h = Harness()
    h.bars = [a: "bar", b: "bar"]
    h.step([a, b])
    #expect(h.tabs.group(of: a) == nil)
    #expect(h.tabs.group(of: b) == nil)
    h.step([b])  // the contention ends; the lone claimant seeds
    let group = try #require(h.tabs.group(of: b))
    #expect(group.members == [b])
    #expect(h.tabs.group(of: a) == nil)
  }

  @Test func aDuplicateListingCannotGiveOneWindowTwoBars() throws {
    var h = Harness()
    h.bars = [a: "one", b: "two"]
    h.step([a, b])
    let listed = [c, c]
    h.tracker.reconcile(pid: 10, listed: listed, alive: [a, b, c])
    var bars = ["one", "two"].makeIterator()
    h.tabs.reconcile(listed: listed, tracker: h.tracker) { _ in bars.next() }
    let first = try #require(h.tabs.group(of: a))
    let second = try #require(h.tabs.group(of: b))
    #expect(first.members == [a, c])
    #expect(second.members == [b])
    #expect(second.active == nil)
  }

  @Test func aBackgroundAppKeepsItsOwnTargetWithoutFocus() throws {
    var h = Harness()
    h.bars = [a: "bar", b: "bar"]
    h.step([a])
    let first = try #require(h.tabs.group(of: a))
    let front = window(200, pid: 20)
    var other = NativeTabGroups<String>(pid: 20)
    h.tracker.reconcile(pid: 20, listed: [front], alive: [front, a])
    other.reconcile(listed: [front], tracker: h.tracker) { _ in "bar" }
    let foreground = try #require(other.group(of: front))
    h.step([b])
    #expect(h.tabs.group(of: b)?.id == first.id)
    #expect(h.tabs.group(of: a)?.active == b)
    #expect(foreground.id != first.id)
    #expect(other.group(of: front)?.active == front)
  }

  @Test func otherProcessesNeverClaimThisAppsBar() {
    var h = Harness()
    let foreign = window(900, pid: 20)
    h.bars = [foreign: "bar"]
    h.step([foreign])
    #expect(h.tabs.group(of: foreign) == nil)
  }

  @Test func confirmedClosureDropsOnlyTheClosedMember() throws {
    var h = Harness()
    h.bars = [a: "bar", b: "bar"]
    h.step([a])
    h.step([b])
    let id = try #require(h.tabs.group(of: b)).id
    for _ in 0..<WindowTracker.closureMisses { h.step([b], alive: [b]) }
    let group = try #require(h.tabs.group(of: b))
    #expect(group.id == id)
    #expect(group.members == [b])
    #expect(h.tabs.group(of: a) == nil)
  }

  @Test func aReusedNumberIsANewWindowNotTheOldTab() throws {
    var h = Harness()
    h.bars = [a: "bar", b: "bar"]
    h.step([a])
    h.step([b])
    let old = try #require(h.tabs.group(of: a))
    h.bars[a] = "other"
    h.step([a], replaced: [a])
    let fresh = try #require(h.tabs.group(of: a))
    #expect(fresh.id != old.id)
    #expect(fresh.members == [a])
    let remaining = try #require(h.tabs.group(of: b))
    #expect(remaining.members == [b])
    #expect(remaining.active == nil)
  }

  @Test func aClosedActiveTabDoesNotPromoteAnUnlistedSibling() throws {
    var h = Harness()
    h.bars = [a: "bar", b: "bar"]
    h.step([a])
    h.step([b])
    for _ in 0..<WindowTracker.closureMisses { h.step([], alive: [a]) }
    let surviving = try #require(h.tabs.group(of: a))
    #expect(surviving.members == [a])
    #expect(surviving.active == nil)
    for _ in 0..<WindowTracker.closureMisses { h.step([], alive: []) }
    #expect(h.tabs.group(of: a) == nil)
    #expect(h.tabs.group(of: b) == nil)
  }

  @Test func appExitEndsEveryGroup() throws {
    var routes = NativeTabRouting<String>(pid: 10)
    _ = routes.reconcile(listed: [a], alive: [a]) { _ in "bar" }
    _ = routes.reconcile(listed: [b], alive: [a, b]) { _ in "bar" }
    let tile = try #require(routes.tile(for: b))
    #expect(routes.isGrouped(tile))
    #expect(routes.terminate().removed == [tile])
    #expect(routes.name(of: tile) == nil)
    #expect(!routes.isGrouped(tile))
  }

  @Test func lostEvidenceDoesNotRedirectAnIndependentWindow() {
    var h = Harness()
    h.bars = [a: "bar", b: "bar"]
    h.step([a])
    h.step([b])
    h.bars[a] = nil
    h.step([b, a])
    #expect(h.tabs.group(of: a) == nil)
    #expect(h.tabs.group(of: b)?.members == [b])
    #expect(h.tracker.listed == [a, b])
  }

  @Test func missingBarReservesOnlyOneProvenLifetime() throws {
    var h = Harness()
    h.bars = [a: "bar", b: "bar"]
    h.step([a])
    h.step([b])
    let original = try #require(h.tabs.group(of: b))
    h.bars = [:]
    h.step([a, c])
    let uncertain = try #require(h.tabs.group(of: a))
    #expect(uncertain.id == original.id && uncertain.active == nil)
    #expect(uncertain.members == [a, b] && h.tabs.group(of: c) == nil)
    h.step([a], replaced: [a])
    #expect(h.tabs.group(of: a) == nil)
    #expect(h.tabs.group(of: b)?.members == [b])
  }

  @Test func recycledWindowAndBarWithoutSurvivorsGetANewIdentity() throws {
    var h = Harness()
    h.bars = [a: "bar"]
    h.step([a])
    let original = try #require(h.tabs.group(of: a))
    h.step([a], replaced: [a])
    let replacement = try #require(h.tabs.group(of: a))
    #expect(replacement.id != original.id)
  }

  // Reported front-window numbers and listing gap, with synthetic bar identities.
  @Test func aChangingWindowNumberDoesNotPullInAnUnprovenWindow() throws {
    let tab1 = window(13643)
    let tab2 = window(14127)
    let other = window(5872)
    var h = Harness()
    h.bars = [tab1: "bar", tab2: "bar"]
    h.step([tab1, other])
    h.step([tab1])  // other drops out of the list but stays open
    let id = try #require(h.tabs.group(of: tab1)).id
    h.step([tab2])
    let group = try #require(h.tabs.group(of: tab2))
    #expect(group.id == id)
    #expect(group.members == [tab1, tab2])
    #expect(group.active == tab2)
    #expect(h.tabs.group(of: other) == nil)
  }
}
