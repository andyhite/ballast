import Testing

@testable import BallastCore

private struct SeededGenerator: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state
  }
}

@Suite struct SpaceModelMixedOperationTests {
  @Test(arguments: [1, 7, 42, 2026, 90210] as [UInt64])
  func mixedOperationsPreserveStackRuns(seed: UInt64) throws {
    var rng = SeededGenerator(state: seed)
    var model = SpaceModel(names: ["A", "B", "C"])
    let windows = (0..<12).map { WindowID(pid: 1, number: $0) }
    for window in windows { model.adopt(window) }
    for step in 0..<400 {
      guard let a = windows.randomElement(using: &rng), let b = windows.randomElement(using: &rng),
        let to = model.spaceOrder.randomElement(using: &rng)
      else {
        Issue.record("Lost all Spaces or windows at step \(step)")
        return
      }
      switch Int.random(in: 0...10, using: &rng) {
      case 0: model.group(a, with: b)
      case 1: model.detachFromGroup(a)
      case 2: model.reorder(a, to: Int.random(in: -1...12, using: &rng))
      case 3: model.reorderTile(a, after: b)
      case 4: model.swap(a, b)
      case 5: model.setFloating(a, Bool.random(using: &rng))
      case 6: model.move(a, to: to)
      case 7: model.moveGroup(containing: a, to: to)
      case 8:
        model.remove(a)
        model.adopt(a, into: to)
      case 9:
        if let from = model.spaceID(containing: a), model.removeSpace(from, into: to) {
          try model.addSpace(named: "Replacement")
        }
      default: _ = model.restoreSessionStack([a, b], selected: b)
      }
      for space in model.spaces {
        for group in space.stackGroups {
          let context = "seed \(seed), step \(step)"
          #expect(group.members.count >= 2, "\(context)")
          #expect(group.members.contains(group.active), "\(context)")
          #expect(space.windows.contains(group.members), "\(context)")
        }
      }
    }
  }
}
