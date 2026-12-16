import Foundation
import Testing

@testable import BallastCore

private let a = WindowID(pid: 10, number: 1)
private let b = WindowID(pid: 20, number: 2)
private let c = WindowID(pid: 30, number: 3)
private let d = WindowID(pid: 40, number: 4)
private let empty = SpaceModel(names: ["Work", "Other"])

private func key(_ id: WindowID) -> WindowKey {
  WindowKey(pid: id.pid, started: 1, number: id.number)
}

private func snapshot(_ model: SpaceModel, _ recovery: Recovery = Recovery()) -> RecoveryState {
  RecoveryState(
    model: model, shown: model.focusedSpace, concealer: Concealer(), carried: recovery, key: key)
}

private func saved() -> RecoveryState {
  var model = empty
  for id in [d, a, b, c] { model.adopt(id) }
  model.group(b, with: a)
  model.group(c, with: a)
  model.selectInGroup(b)
  return snapshot(model)
}

private func place(_ ids: [WindowID], _ recovery: inout Recovery, _ model: inout SpaceModel) {
  for id in ids { #expect(recovery.place(id, key: key(id), in: &model)) }
}

@Suite struct StackGroupRecoveryTests {
  @Test func pendingSelectionAndOrderSurviveSuccessiveInterruptions() throws {
    var state = saved()
    for arrivals in [[], [c], [c, d, a]] {
      var recovery = Recovery(state)
      var model = empty
      place(arrivals, &recovery, &model)
      if arrivals.contains(a) {
        #expect(model.spaces[0].stackGroups.first?.members == [a, c])
        #expect(model.spaces[0].stackGroups.first?.active == a)
      } else {
        #expect(model.spaces[0].stackGroups.isEmpty)
      }
      let data = try JSONEncoder().encode(snapshot(model, recovery))
      state = try JSONDecoder().decode(RecoveryState.self, from: data)
      #expect(state.spaces[0].windows == [d, a, b, c].map(key))
    }
    var recovery = Recovery(state)
    var model = empty
    place([c, a, d, b], &recovery, &model)
    #expect(model.spaces[0].windows == [d, a, b, c])
    #expect(model.spaces[0].stackGroups.first?.members == [a, b, c])
    #expect(model.spaces[0].stackGroups.first?.active == b)
  }

  @Test(arguments: [false, true], [false, true])
  func appendKeepsLateSiblingsAndNewSelection(twoLate: Bool, interrupted: Bool) throws {
    let e = WindowID(pid: 50, number: 5)
    let members = twoLate ? [a, b, c, d] : [a, b, c]
    var original = empty
    for id in [a, b, c, d, e] { original.adopt(id) }
    for id in members.dropFirst() { original.group(id, with: a) }
    original.selectInGroup(b)

    var recovery = Recovery(snapshot(original))
    var model = empty
    let early = twoLate ? [a, d, e] : [a, c, d, e]
    place(early, &recovery, &model)
    #expect(model.group(e, with: early[1]) == true)
    if interrupted {
      let data = try JSONEncoder().encode(snapshot(model, recovery))
      recovery = Recovery(try JSONDecoder().decode(RecoveryState.self, from: data))
      model = empty
      place(early.reversed(), &recovery, &model)
    }
    place(twoLate ? [c, b] : [b], &recovery, &model)
    #expect(model.spaces[0].windows == (twoLate ? [a, b, c, d, e] : [a, b, c, e, d]))
    #expect(model.spaces[0].stackGroups.map(\.members) == [members + [e]])
    #expect(model.spaces[0].stackGroups.first?.active == e)
  }

  @Test(arguments: [false, true], [false, true])
  func lateNeighborsFollowTheExtendedStack(groupedSource: Bool, interrupted: Bool) throws {
    let e = WindowID(pid: 50, number: 5)
    let f = WindowID(pid: 60, number: 6)
    let g = WindowID(pid: 70, number: 7)
    var original = empty
    for id in [a, b, c, d, e, f] { original.adopt(id) }
    original.group(b, with: a)
    original.group(c, with: a)
    original.group(e, with: d)
    if groupedSource {
      original.adopt(g)
      original.group(g, with: f)
    }

    let arrivals =
      groupedSource
      ? [[a, c, f, g], [a, c, g], [a, c, f]]
      : [[a, c, f], [a, f], [c, f], [a, b, c, f]]
    for early in arrivals {
      let source = early.last!
      let other = groupedSource ? [source == g ? f : g] : []
      let expected = [a, b, c, source, d, e] + other
      let late = [a, b, c, d, e].filter { !early.contains($0) }
      let remaining = other.filter { !early.contains($0) }
      for order in [late + remaining, late.reversed() + remaining] {
        var recovery = Recovery(snapshot(original))
        var model = empty
        place(early, &recovery, &model)
        #expect(model.group(source, with: early[0]) == true)
        let partial = snapshot(model, recovery)
        #expect(partial.spaces[0].windows == expected.map(key))
        if interrupted {
          let data = try JSONEncoder().encode(partial)
          recovery = Recovery(try JSONDecoder().decode(RecoveryState.self, from: data))
          model = empty
          place(early.reversed(), &recovery, &model)
        }
        place(order, &recovery, &model)
        let space = model.spaces[0]
        #expect(space.windows == expected)
        #expect(space.stackGroups.count == 2)
        #expect(space.stackGroup(containing: a)?.members == [a, b, c, source])
        #expect(space.stackGroup(containing: a)?.active == source)
        #expect(space.stackGroup(containing: d)?.members == [d, e])
        #expect(space.stackGroup(containing: d)?.active == e)
      }
    }
  }

  enum SoloEdit: CaseIterable { case reorder, float, send }

  @Test(arguments: SoloEdit.allCases, [a, b, c])
  func whollyPendingStackKeepsItsSlot(_ edit: SoloEdit, source: WindowID) throws {
    let siblings = [a, b, c].filter { $0 != source }
    let selected = siblings[1]
    var original = empty
    for id in [a, b, c, d] { original.adopt(id) }
    original.group(b, with: a)
    original.group(c, with: a)
    original.selectInGroup(selected)
    let state = snapshot(original)
    let expected =
      switch edit {
      case .reorder: siblings + [d, source]
      case .float: siblings + [source, d]
      case .send: siblings + [d]
      }

    func check(_ model: SpaceModel) {
      #expect(model.spaces.map(\.windows) == [expected, edit == .send ? [source] : []])
      #expect(model.spaces[0].floating == (edit == .float ? [source] : []))
      #expect(model.spaces.flatMap(\.stackGroups).map(\.members) == [siblings])
      #expect(model.spaces[0].stackGroups.first?.active == selected)
    }

    for early in [[source, d], [d, source]] {
      var recovery = Recovery(state)
      var model = empty
      place(early, &recovery, &model)
      switch edit {
      case .reorder: model.reorder(source, after: d)
      case .float: model.setFloating(source, true)
      case .send: model.move(source, to: model.spaceOrder[1])
      }
      for late in [siblings, Array(siblings.reversed())] {
        var current = model
        var pending = recovery
        for index in late.indices {
          let data = try JSONEncoder().encode(snapshot(current, pending))
          let saved = try JSONDecoder().decode(RecoveryState.self, from: data)
          let home = saved.spaces[0]
          #expect(home.windows == expected.map(key))
          #expect(home.stackGroups.map(\.members) == [siblings.map(key)])
          #expect(home.stackGroups.first?.active == key(selected))

          var restarted = empty
          var resumed = Recovery(saved)
          place(early.reversed() + late, &resumed, &restarted)
          check(restarted)
          place([late[index]], &pending, &current)
        }
        check(current)
      }
    }
  }

  @Test(arguments: [false, true])
  func detachedWindowCannotPullLateNeighborsWithIt(moveFirst: Bool) throws {
    let x = WindowID(pid: 50, number: 5)
    let y = WindowID(pid: 60, number: 6)
    var original = empty
    for id in [x, a, b, c, d, y] { original.adopt(id) }
    original.group(b, with: a)
    original.group(c, with: a)
    var recovery = Recovery(snapshot(original))
    var model = empty
    place([x, b, y], &recovery, &model)
    model.reorder(b, after: moveFirst ? nil : y)
    let expected = moveFirst ? [b, x, a, c, d, y] : [x, a, c, d, y, b]
    try checkLateOrders(
      [a, c, d], in: model, carrying: recovery, expected: expected,
      group: StackGroup(members: [a, c], active: c))
  }

  private func checkLateOrders(
    _ late: [WindowID], in model: SpaceModel, carrying recovery: Recovery, expected: [WindowID],
    group: StackGroup
  ) throws {
    func discover(_ late: [WindowID], in model: SpaceModel, carrying recovery: Recovery) throws {
      let data = try JSONEncoder().encode(snapshot(model, recovery))
      let saved = try JSONDecoder().decode(RecoveryState.self, from: data)
      #expect(saved.spaces[0].windows == expected.map(key))
      var resumed = Recovery(saved)
      var restarted = empty
      place(expected.reversed(), &resumed, &restarted)
      #expect(restarted.spaces[0].windows == expected)
      #expect(restarted.spaces[0].stackGroups == [group])
      if late.isEmpty {
        #expect(model.spaces[0].windows == expected)
        #expect(model.spaces[0].stackGroups == restarted.spaces[0].stackGroups)
      }
      for id in late {
        var next = model
        var remaining = recovery
        place([id], &remaining, &next)
        try discover(late.filter { $0 != id }, in: next, carrying: remaining)
      }
    }
    try discover(late, in: model, carrying: recovery)
  }

  @Test(arguments: [a, b], [false, true])
  func dissolvedStackKeepsItsSlotForLateNeighbors(moved: WindowID, bothPresent: Bool) throws {
    let first = WindowID(pid: 100, number: 10)
    let last = WindowID(pid: 60, number: 6)
    let survivor = moved == a ? b : a
    var original = empty
    for id in [first, a, b, c, d, last] { original.adopt(id) }
    original.group(b, with: a)
    original.group(d, with: c)
    var recovery = Recovery(snapshot(original))
    var model = empty
    place([first, moved, last], &recovery, &model)
    if bothPresent { place([survivor], &recovery, &model) }
    model.reorder(moved, after: nil)
    let expected = [moved, first, survivor, c, d, last]
    try checkLateOrders(
      bothPresent ? [c, d] : [survivor, c, d], in: model, carrying: recovery, expected: expected,
      group: StackGroup(members: [c, d], active: d))
  }

  enum Edit: CaseIterable { case move, detach, ungroup, close, float, reorder, select }

  @Test(arguments: Edit.allCases, [true, false])
  func aLateMemberRespectsInterveningEdits(_ edit: Edit, interrupted: Bool) {
    var recovery = Recovery(saved())
    var model = empty
    place([a, d, c], &recovery, &model)
    switch edit {
    case .move: model.move(a, to: model.spaceOrder[1])
    case .detach: model.detachFromGroup(a)
    case .ungroup: model.ungroup(containing: a)
    case .close:
      model.remove(a)
      model.adopt(a)  // Same number, new window.
    case .float: model.setFloating(a, true)
    case .reorder: model.reorder(a, to: 0)
    case .select: model.selectInGroup(c)
    }
    let before = model.spaces.map(\.windows)
    if interrupted {
      recovery = Recovery(snapshot(model, recovery))
      model = empty
      place([d, c, a], &recovery, &model)
    }
    place([b], &recovery, &model)
    #expect(model.spaces.map { $0.windows.filter { $0 != b } } == before)
    let groups = model.spaces.flatMap(\.stackGroups)
    switch edit {
    case .ungroup: #expect(groups.isEmpty)
    case .select:
      #expect(groups.map(\.members) == [[a, b, c]])
      #expect(groups.first?.active == c)
    default:
      #expect(groups.map(\.members) == [[b, c]])
      #expect(groups.first?.active == b)
      #expect(model.spaces[0].windows.contains([b, c]))
    }
  }

  @Test func removingAStillUnmatchedSelectionDoesNotRestoreAnImpostor() {
    var recovery = Recovery(saved())
    var model = empty
    place([c], &recovery, &model)
    recovery.prune(started: { $0 == b.pid ? 2 : nil }, alive: nil)
    let reused = WindowKey(pid: b.pid, started: 2, number: b.number)
    #expect(!recovery.place(b, key: reused, in: &model))
    model.adopt(b)
    place([a], &recovery, &model)
    #expect(model.spaces[0].stackGroups.map(\.members) == [[a, c]])
    #expect(model.spaces[0].stackGroups.first?.active == a)
    model.remove(c)
    #expect(model.spaces[0].stackGroups.isEmpty)
  }

  @Test func confirmedClosureRetiresPendingMembershipBeforeNumberReuse() {
    var recovery = Recovery(saved())
    var model = empty
    place([a], &recovery, &model)
    recovery.prune(started: { _ in nil }, alive: [a, d])
    recovery = Recovery(snapshot(model, recovery))
    model = empty
    place([a], &recovery, &model)
    for id in [b, c] {
      #expect(!recovery.place(id, key: key(id), in: &model))
      model.adopt(id)
    }
    #expect(model.spaces[0].stackGroups.isEmpty)
  }

  @Test func aReplacementCannotRejoinEvenBeforeTheSecondMemberArrives() {
    var tracker = WindowTracker()
    var session = SpaceSession(model: empty)
    var recovery = Recovery(saved())
    for replaced: Set<WindowID> in [[], [a]] {
      let delta = tracker.reconcile(pid: a.pid, listed: [a], alive: [a], replaced: replaced)
      session.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: key)
    }
    place([b, c], &recovery, &session.model)
    #expect(session.model.spaces[0].stackGroups.map(\.members) == [[b, c]])
  }

  @Test func removingTheHomeSpaceKeepsPendingMembersWithTheirTile() {
    var recovery = Recovery(saved())
    var model = empty
    place([a, c], &recovery, &model)
    let config = Configuration(spaces: [.init(id: 1, name: "Other")])
    recovery.reconcile(
      &model, with: config, destinations: [empty.spaceOrder[0]: empty.spaceOrder[1]], key: key)
    place([b, d], &recovery, &model)
    #expect(model.spaces.map(\.windows) == [[d, a, b, c]])
    #expect(model.spaces[0].stackGroups.first?.members == [a, b, c])
    #expect(model.spaces[0].stackGroups.first?.active == b)
  }

  @Test func aPendingNativeTileUsesItsCurrentHostOnTheNextSave() throws {
    let tile = WindowID(pid: a.pid, number: -1)
    let host = WindowID(pid: a.pid, number: 99)
    var model = empty
    var recovery = Recovery(saved())
    #expect(recovery.place(tile, key: key(a), in: &model))
    place([c], &recovery, &model)
    let state = RecoveryState(
      model: model, shown: model.focusedSpace, concealer: Concealer(), carried: recovery
    ) { key($0 == tile ? host : $0) }
    let data = try JSONEncoder().encode(state)
    recovery = Recovery(try JSONDecoder().decode(RecoveryState.self, from: data))
    model = empty
    place([c, b, host, d], &recovery, &model)
    #expect(model.spaces[0].windows == [d, host, b, c])
    #expect(model.spaces[0].stackGroups.map(\.members) == [[host, b, c]])
    #expect(model.spaces[0].stackGroups.first?.active == b)
  }

  @Test(arguments: [false, true], [false, true])
  func switchedHostKeepsLateNeighborsAfterItsStack(complete: Bool, transfer: Bool) throws {
    let host = WindowID(pid: a.pid, number: 99)
    let e = WindowID(pid: 50, number: 5)
    let f = WindowID(pid: 60, number: 6)
    var original = empty
    for id in [a, b, c, d, e, f] { original.adopt(id) }
    original.group(b, with: a)
    original.group(c, with: a)
    original.selectInGroup(a)
    original.group(e, with: d)

    var model = empty
    var recovery = Recovery(snapshot(original))
    place(complete ? [a, b, c, f] : [a, b, f], &recovery, &model)
    func current(_ id: WindowID) -> WindowKey { key(id == a ? host : id) }
    var restarted = empty
    if transfer {
      let destination = empty.spaceOrder[1]
      let config = Configuration(spaces: [.init(id: destination.rawValue, name: "Other")])
      recovery.reconcile(
        &model, with: config, destinations: [empty.spaceOrder[0]: destination], key: current)
      restarted = SpaceModel(configuration: config)
    }
    let partial = RecoveryState(
      model: model, shown: model.focusedSpace, concealer: Concealer(), carried: recovery,
      key: current)
    let data = try JSONEncoder().encode(partial)
    let saved = try JSONDecoder().decode(RecoveryState.self, from: data)
    let expected = [host, b, c, d, e, f]
    #expect(saved.spaces[0].windows == expected.map(key))

    func check(_ space: Space, first: WindowID) {
      #expect(space.windows == [first, b, c, d, e, f])
      let stack = StackGroup(members: [first, b, c], active: first)
      #expect(space.stackGroup(containing: first) == stack)
      #expect(space.stackGroup(containing: d) == StackGroup(members: [d, e], active: e))
    }
    place(complete ? [d, e] : [d, e, c], &recovery, &model)
    check(model.spaces[0], first: a)
    var resumed = Recovery(saved)
    place(expected.reversed(), &resumed, &restarted)
    check(restarted.spaces[0], first: host)
  }

  @Test func aReusedTileCannotAnchorItsFormerNeighbors() {
    var original = empty
    for id in [a, b, c, d] { original.adopt(id) }
    original.group(b, with: a)
    original.group(d, with: c)
    var recovery = Recovery(snapshot(original))
    var session = SpaceSession(model: empty)
    place([a, b], &recovery, &session.model)
    session.apply(
      WindowDelta(removed: [a, b]), decisions: [:], fixed: [], recovery: &recovery, key: key)
    session.model.adopt(a)
    #expect(snapshot(session.model, recovery).spaces[0].windows == [c, d, a].map(key))
    place([d, c], &recovery, &session.model)
    #expect(session.model.spaces[0].windows == [c, d, a])
    #expect(session.model.spaces[0].stackGroups == [StackGroup(members: [c, d], active: d)])
  }

  @Test func aMoveBeforeAnySiblingAppearsRetiresOnlyThatMatch() {
    var recovery = Recovery(saved())
    var model = empty
    place([d, a], &recovery, &model)
    model.reorder(a, to: 0)
    place([c, b], &recovery, &model)
    #expect(model.spaces[0].stackGroups.map(\.members) == [[b, c]])
    #expect(model.spaces[0].windows.first == a)
  }
}
