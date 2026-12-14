import BallastCore
import Testing

private let laptop = DisplaySetup(hasBuiltIn: true, externalCount: 0)
private let docked = DisplaySetup(hasBuiltIn: true, externalCount: 1)
private let desk = DisplaySetup(hasBuiltIn: false, externalCount: 1)
private let twoExternals = DisplaySetup(hasBuiltIn: false, externalCount: 2)

private func ids(_ count: Int) -> [SpaceID] {
  SpaceModel(names: (0..<count).map { "S\($0)" }).spaceOrder
}

private func assertEachSpaceOnce(_ r: SpaceResolution, _ order: [SpaceID]) {
  #expect(Set(r.spaces.keys) == Set(order))
  let roles = Set(r.spaces.values.map(\.role))
  let listed = roles.flatMap { r.spaces(on: $0) }
  #expect(listed.sorted { $0.rawValue < $1.rawValue } == order.sorted { $0.rawValue < $1.rawValue })
  for (role, id) in r.visible { #expect(r.spaces[id]?.role == role) }
}

@Suite struct SpaceMappingTests {
  @Test func focusedSpaceFollowsItsScreenWhenDockingAndStaysVisibleOnCollapse() {
    let s = ids(3)
    let saved = SetupMapping(assignments: [
      s[0]: SpaceAssignment(role: .builtIn),
      s[1]: SpaceAssignment(role: .external(1), layout: LayoutName("columns")),
      s[2]: SpaceAssignment(role: .builtIn),
    ])

    let dock = SpaceMapper.resolve(setup: docked, spaceOrder: s, focused: s[1], saved: saved)
    #expect(
      dock.spaces[s[1]]
        == ResolvedSpace(role: .external(1), layout: LayoutName("columns"), isFallback: false))
    #expect(dock.visible[.external(1)] == s[1])
    #expect(dock.visible[.builtIn] == s[0])

    // Collapse: the external role is gone; the focused Space lands on primary and wins there.
    let collapsed = SpaceMapper.resolve(
      setup: laptop, spaceOrder: s, focused: s[1], saved: saved, priorVisible: dock.visible)
    #expect(collapsed.spaces[s[1]]?.role == .builtIn)
    #expect(collapsed.spaces[s[1]]?.isFallback == true)
    #expect(collapsed.spaces[s[1]]?.layout == LayoutName("columns"))
    #expect(collapsed.visible[.builtIn] == s[1])
    assertEachSpaceOnce(collapsed, s)
  }

  @Test func unsavedSetupDistributesInOrderWithStack() {
    let s = ids(5)
    let r = SpaceMapper.resolve(setup: docked, spaceOrder: s, focused: nil, saved: nil)
    #expect(r.spaces(on: .builtIn) == [s[0], s[2], s[4]])
    #expect(r.spaces(on: .external(1)) == [s[1], s[3]])
    #expect(r.spaces.values.allSatisfy { $0.layout == .stack && !$0.isFallback })
    #expect(r.visible == [.builtIn: s[0], .external(1): s[1]])
    assertEachSpaceOnce(r, s)
  }

  @Test func missingRoleAndUnmappedSpaceFallBackToPrimary() {
    let s = ids(3)
    let saved = SetupMapping(assignments: [
      s[0]: SpaceAssignment(role: .external(2)),
      s[1]: SpaceAssignment(role: .external(1)),
    ])
    let r = SpaceMapper.resolve(setup: desk, spaceOrder: s, focused: nil, saved: saved)
    #expect(r.spaces[s[0]]?.role == .external(1))
    #expect(r.spaces[s[0]]?.isFallback == true)
    #expect(r.spaces[s[1]]?.isFallback == false)
    #expect(r.spaces[s[2]] == ResolvedSpace(role: .external(1), layout: .stack, isFallback: true))
    assertEachSpaceOnce(r, s)
  }

  @Test func fewerSpacesThanDisplaysLeavesExtrasUnassigned() {
    let s = ids(1)
    let r = SpaceMapper.resolve(setup: twoExternals, spaceOrder: s, focused: s[0], saved: nil)
    #expect(r.visible == [.external(1): s[0]])
    #expect(r.spaces(on: .external(2)).isEmpty)
    assertEachSpaceOnce(r, s)
  }

  @Test func visiblePrefersFocusedThenValidPriorThenFirst() {
    let s = ids(4)
    let saved = SetupMapping(
      assignments: Dictionary(
        uniqueKeysWithValues: s.map {
          ($0, SpaceAssignment(role: .builtIn))
        }))
    func visible(focused: SpaceID?, prior: [ScreenRole: SpaceID]) -> SpaceID? {
      SpaceMapper.resolve(
        setup: laptop, spaceOrder: s, focused: focused, saved: saved, priorVisible: prior
      ).visible[.builtIn]
    }
    #expect(visible(focused: s[2], prior: [.builtIn: s[1]]) == s[2])
    #expect(visible(focused: nil, prior: [.builtIn: s[1]]) == s[1])
    // A prior pointing at a Space that is not on this display is ignored.
    #expect(
      visible(focused: nil, prior: [.builtIn: SpaceModel(names: ["x"]).spaceOrder[0]]) == s[0])
    #expect(visible(focused: nil, prior: [:]) == s[0])
  }

  @Test func inputsAreNotChangedAndIdenticalInputGivesIdenticalResult() {
    let s = ids(4)
    let saved = SetupMapping(assignments: [s[0]: SpaceAssignment(role: .external(1))])
    let before = saved
    let a = SpaceMapper.resolve(setup: laptop, spaceOrder: s, focused: s[3], saved: saved)
    let b = SpaceMapper.resolve(setup: laptop, spaceOrder: s, focused: s[3], saved: saved)
    #expect(a == b)
    #expect(saved == before)
    #expect(a.spaces.count == s.count)
  }
}
