import BallastCore
import Testing

private let a = WindowID(pid: 10, number: 1)
private let b = WindowID(pid: 10, number: 2)
private let c = WindowID(pid: 20, number: 1)
private let d = WindowID(pid: 30, number: 1)
private let e = WindowID(pid: 40, number: 1)
private let f = WindowID(pid: 50, number: 1)

private func makeModel(_ first: [WindowID], _ second: [WindowID] = []) -> SpaceModel {
  var model = SpaceModel(names: ["Work", "Other"])
  for id in first { model.adopt(id) }
  for id in second { model.adopt(id, into: model.spaceOrder[1]) }
  return model
}

private func expectOrder(_ model: SpaceModel, _ order: [[WindowID]]) {
  #expect(model.spaces.map(\.windows) == order)
  let all = model.spaces.flatMap(\.windows)
  #expect(Set(all).count == all.count)
  for space in model.spaces {
    #expect(Set(space.recency) == Set(space.windows))
    #expect(space.recency.count == space.windows.count)
    for id in space.windows { #expect(model.spaceID(containing: id) == space.id) }
    let grouped = space.stackGroups.flatMap(\.members)
    #expect(Set(grouped).count == grouped.count)
    #expect(space.floating.isDisjoint(with: grouped))
    for group in space.stackGroups {
      #expect(group.members.count >= 2)
      #expect(group.members.contains(group.active))
      #expect(space.windows.contains(group.members))
    }
  }
}

@Suite struct StackGroupTests {
  @Test func nonadjacentSourcesFromBothSidesAppendAtTheTarget() {
    var model = makeModel([a, c, b, d, e, f])
    #expect(model.group(a, with: b) == true)
    expectOrder(model, [[c, b, a, d, e, f], []])
    #expect(model.spaces[0].stackGroup(containing: b)?.active == a)
    #expect(model.group(f, with: b) == true)
    expectOrder(model, [[c, b, a, f, d, e], []])
    #expect(model.spaces[0].stackGroups.map(\.members) == [[b, a, f]])
    #expect(model.spaces[0].stackGroup(containing: a)?.active == f)
  }

  @Test func movesOnlyTheChosenMemberBetweenGroups() {
    var model = makeModel([a, b, c, d, e, f])
    model.group(b, with: a)
    model.group(c, with: b)
    model.group(f, with: e)
    model.selectInGroup(b)
    model.group(b, with: e)
    expectOrder(model, [[a, c, d, e, f, b], []])
    #expect(model.spaces[0].stackGroup(containing: a)?.members == [a, c])
    #expect(model.spaces[0].stackGroup(containing: a)?.active == c)
    #expect(model.spaces[0].stackGroup(containing: e)?.members == [e, f, b])
    #expect(model.spaces[0].stackGroup(containing: f)?.active == b)
    model.group(a, with: f)
    expectOrder(model, [[c, d, e, f, b, a], []])
    #expect(model.spaces[0].stackGroups.map(\.members) == [[e, f, b, a]])
    #expect(model.spaces[0].stackGroups.first?.active == a)
  }

  @Test func invalidMembershipAndStaleSelectionsAreAtomic() {
    var model = makeModel([a, b, c, d, e], [f])
    model.group(b, with: a)
    model.setFloating(c, true)
    model.remove(d)
    let before = model
    let invalid = [(a, a), (b, a), (a, b), (a, f), (f, b), (c, a), (b, c), (d, a), (b, d)]
    for (source, target) in invalid {
      #expect(model.group(source, with: target) == false)
      #expect(model == before)
    }
    for id in [d, e] {
      #expect(model.selectInGroup(id) == false)
      #expect(model.cycleGroup(containing: id, direction: .next) == nil)
      #expect(model.detachFromGroup(id) == false)
      #expect(model.ungroup(containing: id) == false)
    }
    #expect(model.adopt(a, into: model.spaceOrder[1]) == false)
    #expect(model.swap(a, b) == false)
    model.reorder(b, to: 1)
    #expect(model == before)
    expectOrder(model, [[a, b, c, e], [f]])
  }

  @Test func cyclesFromSelectionNotAnchorAndWrapsWithoutReordering() {
    var model = makeModel([a, b, c, d])
    model.group(b, with: a)
    model.group(c, with: b)
    model.focus(d)
    let recency = model.spaces[0].recency
    #expect(model.cycleGroup(containing: b, direction: .next) == a)
    #expect(model.cycleGroup(containing: b, direction: .previous) == c)
    #expect(model.cycleGroup(containing: a, direction: .previous) == b)
    #expect(model.selectInGroup(a) == true)
    #expect(model.cycleGroup(containing: c, direction: .next) == b)
    #expect(model.spaces[0].recency == recency)
    #expect(model.focusTarget == d)
    model.focus(c)
    #expect(model.spaces[0].stackGroups.first?.active == c)
    #expect(model.spaces[0].stackGroups.first?.members == [a, b, c])
    expectOrder(model, [[a, b, c, d], []])
  }

  @Test func closingActiveChoosesNextThenWrapsAndInactiveCloseKeepsSelection() {
    var model = makeModel([a, b, c, d, e])
    for id in [b, c, d, e] { model.group(id, with: a) }
    model.focus(b)
    var session = SpaceSession(model: model)
    var recovery = Recovery()
    session.apply(
      WindowDelta(removed: [b, b]), decisions: [:], fixed: [], recovery: &recovery,
      key: { _ in nil })
    model = session.model
    #expect(model.spaces[0].stackGroups.first?.active == c)
    model.remove(a)
    #expect(model.spaces[0].stackGroups.first?.active == c)
    model.selectInGroup(e)
    model.remove(e)
    #expect(model.spaces[0].stackGroups.first?.active == c)
    expectOrder(model, [[c, d], []])
    model.remove(c)
    #expect(model.spaces[0].stackGroups.isEmpty)
    #expect(model.spaceID(containing: c) == nil)
    model.adopt(c)
    expectOrder(model, [[d, c], []])
    #expect(model.spaces[0].stackGroups.isEmpty)
  }

  @Test func detachAndFloatLeaveSurvivorsTogetherAndUngroupExpandsInPlace() {
    var model = makeModel([e, a, b, c, d, f])
    for id in [b, c, d] { model.group(id, with: a) }
    model.selectInGroup(b)
    #expect(model.detachFromGroup(b) == true)
    expectOrder(model, [[e, a, c, d, b, f], []])
    #expect(model.spaces[0].stackGroups.first?.active == c)
    model.setFloating(a, true)
    #expect(model.spaces[0].floating == [a])
    #expect(model.spaces[0].stackGroups.first?.members == [c, d])
    #expect(model.spaces[0].stackGroups.first?.active == c)
    expectOrder(model, [[e, c, d, a, b, f], []])
    model.setFloating(a, false)
    #expect(model.ungroup(containing: d) == true)
    #expect(model.spaces[0].stackGroups.isEmpty)
    expectOrder(model, [[e, c, d, a, b, f], []])
  }

  @Test func movesAndSpaceRemovalKeepTheDestinationGroupIntact() {
    var model = makeModel([a, b, c], [d, e, f])
    let work = model.spaceOrder[0]
    let other = model.spaceOrder[1]
    model.group(b, with: a)
    model.group(c, with: a)
    model.group(e, with: d)
    model.move(c, to: other, at: 1)
    expectOrder(model, [[a, b], [d, e, c, f]])
    #expect(model.spaces[0].stackGroups.first?.active == a)
    #expect(model.spaces[1].stackGroups.first?.active == e)
    model.removeSpace(work, into: other)
    expectOrder(model, [[d, e, c, f, a, b]])
    #expect(model.spaces[0].stackGroup(containing: b)?.active == a)
    #expect(model.spaces[0].stackGroup(containing: d)?.active == e)
    #expect(model.focusTarget == c)
  }

  @Test func ordinaryInsertionsAndSwapsNeverSplitSurvivingRuns() {
    var model = makeModel([a, b, c, d, e, f])
    model.group(c, with: b)
    model.group(d, with: b)
    model.reorder(f, to: 2)
    expectOrder(model, [[a, f, b, c, d, e], []])
    model.reorder(a, after: b)
    expectOrder(model, [[f, b, c, d, a, e], []])
    model.swap(c, e)
    expectOrder(model, [[f, b, d, e, a, c], []])
    #expect(model.spaces[0].stackGroups.first?.members == [b, d])
    model.reorder(b, to: .max)
    #expect(model.spaces[0].stackGroups.isEmpty)
    expectOrder(model, [[f, d, e, a, c, b], []])
  }

  @Test func aReusedNumberDoesNotInheritTheOldMembership() {
    var tracker = WindowTracker()
    var session = SpaceSession(model: makeModel([a, b, c]))
    tracker.reconcile(pid: a.pid, listed: [a, b], alive: [a, b])
    session.model.group(b, with: a)
    session.model.group(c, with: a)
    session.model.selectInGroup(b)
    let delta = tracker.reconcile(pid: a.pid, listed: [a, b], alive: [a, b], replaced: [b])
    var recovery = Recovery()
    session.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: { _ in nil })
    expectOrder(session.model, [[a, c, b], []])
    #expect(session.model.spaces[0].stackGroups.map(\.members) == [[a, c]])
    #expect(session.model.spaces[0].stackGroups.first?.active == c)
  }
}
