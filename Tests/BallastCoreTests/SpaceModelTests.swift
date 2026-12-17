import Testing

@testable import BallastCore

private let finder1 = WindowID(pid: 10, number: 1)
private let finder2 = WindowID(pid: 10, number: 2)
private let safari = WindowID(pid: 20, number: 1)
private let notes = WindowID(pid: 30, number: 1)
private let mail = WindowID(pid: 40, number: 1)

/// Every tracked window sits in exactly one Space, once.
private func expectEachWindowOnce(_ model: SpaceModel, _ expected: Set<WindowID>) {
  let all = model.spaces.flatMap(\.windows)
  #expect(all.count == Set(all).count)
  #expect(Set(all) == expected)
  for space in model.spaces {
    for window in space.windows { #expect(model.spaceID(containing: window) == space.id) }
    #expect(space.floating.isSubset(of: Set(space.windows)))
  }
}

@Suite struct SpaceModelTests {
  @Test func emptyInputsUseDefaultSpaces() {
    let defaults = SpaceModel(configuration: .defaults)
    #expect(SpaceModel(names: []) == defaults)
    #expect(SpaceModel(configuration: Configuration(spaces: [])) == defaults)
  }

  @Test func malformedStacksRefuseEditsWithoutChangingOrder() throws {
    var model = SpaceModel(names: ["A"])
    for window in [finder1, finder2, safari] { model.adopt(window) }
    let original = model
    #expect(model.restoreSessionStack([finder1, finder2], selected: safari) == false)
    #expect(model.restoreSessionStack([finder1, finder1], selected: finder1) == false)
    #expect(model == original)
    var space = try #require(model.spaces.first)
    for group in [
      StackGroup(members: [finder1, finder2], active: safari),
      StackGroup(members: [finder2, finder1], active: finder1),
      StackGroup(members: [finder1, safari], active: safari),
      StackGroup(members: [finder1, mail], active: finder1),
    ] {
      space.stackGroups = [group]
      let before = space
      #expect(space.group(safari, with: finder1) == false)
      #expect(space.leaveStack(finder1) == nil)
      #expect(space == before)
    }
    var invalid = StackGroup(members: [finder1, finder2], active: safari)
    #expect(invalid.cycle(.next) == nil)
    #expect(invalid.active == safari)
  }

  @Test(arguments: [false, true])
  func chainedRemovalsReportTheSurvivor(reverse: Bool) {
    var model = SpaceModel(names: ["A", "B", "C"])
    let ids = model.spaceOrder
    let (a, b, c) = (ids[0], ids[1], ids[2])
    model.adopt(finder1, into: a)
    model.adopt(finder2, into: b)
    let config = Configuration(spaces: [.init(id: c.rawValue, name: "C")])
    let links = [(a, b), (b, c)]
    for downstreamFirst in [false, true] {
      var copy = model
      if downstreamFirst { copy.moveSpace(b, to: 0) }
      var destinations: [SpaceID: SpaceID] = [:]
      for (from, to) in reverse ? Array(links.reversed()) : links { destinations[from] = to }
      let removed = copy.reconcile(with: config, destinations: destinations)
      #expect(removed == [a: c, b: c])
      #expect(copy.space(c)?.windows == [finder2, finder1])
    }
  }

  @Test func duplicateNotificationsAdoptOnce() {
    var model = SpaceModel(names: ["One", "Two"])
    let two = model.spaceOrder[1]
    #expect(model.adopt(safari) == true)
    #expect(model.adopt(safari) == false)
    #expect(model.adopt(safari, into: two) == false)
    #expect(model.space(model.spaceOrder[0])?.windows == [safari])
    #expect(model.space(two)?.windows == [])
    #expect(model.remove(safari) == true)
    #expect(model.remove(safari) == false)
    expectEachWindowOnce(model, [])
  }

  @Test func twoWindowsOfOneAppAreTrackedSeparately() {
    var model = SpaceModel(names: ["One", "Two"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    model.adopt(finder1, into: one)
    model.adopt(finder2, into: two)
    model.move(finder1, to: two, at: 0)
    #expect(model.space(two)?.windows == [finder1, finder2])
    model.remove(finder2)
    #expect(model.space(two)?.windows == [finder1])
    expectEachWindowOnce(model, [finder1])
  }

  @Test func floatingWindowsAreMembersOnce() {
    var model = SpaceModel(names: ["One", "Two"])
    let two = model.spaceOrder[1]
    model.adopt(notes, floating: true)
    model.adopt(safari)
    model.move(notes, to: two)
    #expect(model.space(two)?.floating == [notes])
    #expect(model.space(model.spaceOrder[0])?.floating == [])
    model.setFloating(notes, false)
    #expect(model.space(two)?.floating == [])
    expectEachWindowOnce(model, [notes, safari])
  }

  @Test func renameAndReorderKeepIdentityMembershipAndFocus() throws {
    var model = SpaceModel(names: ["One", "Two", "Three"])
    let ids = model.spaceOrder
    model.adopt(safari, into: ids[0])
    model.adopt(notes, into: ids[0])
    model.adopt(mail, into: ids[2])
    model.focus(notes)
    let before = model

    #expect(model.rename(ids[0], to: "Three") == true)
    #expect(model.moveSpace(ids[2], to: 0) == true)
    #expect(model.spaceOrder == [ids[2], ids[0], ids[1]])
    #expect(model.space(ids[0])?.name == "Three")
    #expect(model.space(ids[2])?.name == "Three")
    for id in ids {
      #expect(model.space(id)?.windows == before.space(id)?.windows)
      #expect(model.space(id)?.lastFocus == before.space(id)?.lastFocus)
    }
    #expect(model.focusedSpace == before.focusedSpace)
    #expect(model.focusTarget == notes)

    // New Spaces get fresh IDs, never a renamed or moved Space's.
    #expect(try !ids.contains(model.addSpace(named: "One")))
  }

  @Test func presentationAloneCannotMutateMembership() {
    var model = SpaceModel(names: ["One", "Two"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    model.adopt(safari, into: one)
    model.adopt(notes, into: one)
    let membership = model.spaces.map(\.windows)

    // A presentation consumer only ever gets value copies.
    var copy = model.spaces
    copy.reverse()
    model.focusSpace(two)
    model.moveSpace(two, to: 0)
    model.rename(one, to: "Renamed")
    model.moveSpace(two, to: 1)

    #expect(model.spaces.map(\.windows) == membership)
    #expect(model.space(one)?.lastFocus == safari)
    #expect(model.focusTarget == nil)
  }

  @Test func closingTheFocusedWindowFocusesTheMostRecentRemaining() {
    var model = SpaceModel(names: ["One"])
    let one = model.spaceOrder[0]
    for window in [safari, notes, mail] { model.adopt(window) }
    model.focus(notes)
    model.focus(mail)
    model.focus(safari)

    model.remove(safari)
    #expect(model.focusTarget == mail)
    #expect(model.space(one)?.windows == [notes, mail])
    model.remove(mail)
    #expect(model.focusTarget == notes)
    model.remove(notes)
    #expect(model.focusTarget == nil)
    #expect(model.space(one)?.windows == [])
  }

  @Test func closingWithIdenticalHistoryIsDeterministic() {
    func run() -> [WindowID?] {
      var model = SpaceModel(names: ["One"])
      for window in [safari, notes, mail, finder1] { model.adopt(window) }
      model.focus(mail)
      var targets: [WindowID?] = []
      for window in [mail, safari, finder1, notes] {
        model.remove(window)
        targets.append(model.focusTarget)
      }
      return targets
    }
    #expect(run() == [safari, notes, notes, nil])
    #expect(run() == run())
  }

  @Test func movingBetweenPopulatedSpacesKeepsExactOrder() {
    var model = SpaceModel(names: ["One", "Two"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    for window in [safari, notes, mail] { model.adopt(window, into: one) }
    for window in [finder1, finder2] { model.adopt(window, into: two) }
    model.focus(notes)

    #expect(model.move(notes, to: two, at: 1) == true)
    #expect(model.space(one)?.windows == [safari, mail])
    #expect(model.space(two)?.windows == [finder1, notes, finder2])
    #expect(model.space(two)?.lastFocus == notes)
    #expect(model.space(one)?.lastFocus == safari)

    #expect(model.move(mail, to: two) == true)
    #expect(model.space(two)?.windows == [finder1, notes, finder2, mail])
    #expect(model.reorder(mail, to: 0) == true)
    #expect(model.space(two)?.windows == [mail, finder1, notes, finder2])
    #expect(model.move(WindowID(pid: 99, number: 1), to: one) == false)
    expectEachWindowOnce(model, [safari, notes, mail, finder1, finder2])
  }

  @Test func emptyingTheLastSlotKeepsTheSpace() {
    var model = SpaceModel(names: ["One", "Two"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    model.adopt(safari, into: one)
    model.adopt(notes, into: two)
    model.focus(safari)

    model.move(safari, to: two, at: 0)
    #expect(model.spaceOrder == [one, two])
    #expect(model.space(one)?.windows == [])
    #expect(model.space(one)?.lastFocus == nil)
    #expect(model.focusTarget == nil)
    #expect(model.space(two)?.windows == [safari, notes])

    model.remove(safari)
    model.remove(notes)
    #expect(model.spaceOrder == [one, two])
    #expect(model.spaces.allSatisfy { $0.windows.isEmpty && $0.lastFocus == nil })
    #expect(model.adopt(mail, into: one) == true)
    #expect(model.space(one)?.lastFocus == mail)
  }

  @Test func focusFollowsTheWindowsSpaceAndIgnoresUntracked() {
    var model = SpaceModel(names: ["One", "Two"])
    let two = model.spaceOrder[1]
    model.adopt(mail, into: two)
    #expect(model.focus(safari) == false)
    #expect(model.focusedSpace == model.spaceOrder[0])
    #expect(model.focus(mail) == true)
    #expect(model.focusedSpace == two)
    #expect(model.focusTarget == mail)
  }

  @Test func spaceIDsNeverWrapAtTheLimit() throws {
    let top = UInt64.max
    func config(_ ids: [UInt64], next: UInt64? = nil) -> Configuration {
      var c = Configuration(spaces: ids.map { .init(id: $0, name: "S\($0)") })
      c.nextSpaceID = next
      return c
    }
    // The maximum or its predecessor as an ID, nextSpaceID omitted: nothing left, nothing changes.
    for ids in [[1, top], [1, top - 1]] as [[UInt64]] {
      var model = SpaceModel(configuration: config(ids))
      let before = model
      #expect(throws: SpaceIDsExhausted()) { try model.addSpace(named: "X") }
      #expect(model == before)
    }

    // Explicit nextSpaceID at the predecessor: handed out once, then exhausted.
    var model = SpaceModel(configuration: config([1], next: top - 1))
    #expect(try model.addSpace(named: "Edge").rawValue == top - 1)
    #expect(throws: SpaceIDsExhausted()) { try model.addSpace(named: "X") }

    // Reconciling with a configuration that lists the maximum, or reserves it, exhausts too,
    // and removing that Space later never frees its ID.
    for target in [config([1, top]), config([1], next: top)] {
      var model = SpaceModel(configuration: config([1]))
      model.reconcile(with: target)
      #expect(throws: SpaceIDsExhausted()) { try model.addSpace(named: "X") }
      model.reconcile(with: config([1]))
      #expect(model.spaceOrder.map(\.rawValue) == [1])
      #expect(throws: SpaceIDsExhausted()) { try model.addSpace(named: "X") }
    }
  }
}
