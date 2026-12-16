import CoreGraphics
import Testing

@testable import BallastCore

@Suite struct CompareAnchorTests {
  private let fixture = SpaceTransitionTests()
  private let first = WindowID(pid: 10, number: 1)
  private let sibling = WindowID(pid: 10, number: 2)

  @Test func comparisonSuspendsAnchoredSizingAndRestoresItOnExit() throws {
    var (spaces, desktop) = try fixture.start()
    var tracker = WindowTracker()
    tracker.reconcile(pid: first.pid, listed: [first, sibling], alive: nil)
    let name = try #require(tracker.name(of: first))
    let saved: [WindowID: WindowAnchor] = [
      first: .init(width: 0.7, height: nil), sibling: .init(width: 0.3, height: 0.5),
    ]
    spaces.anchors = saved

    let space = try #require(spaces.model.space(fixture.one))
    let input = LayoutInput(
      screen: desktop.screens[0], screens: desktop.screens, config: .defaults,
      windows: space.windows, floating: [], minimums: [:], frames: desktop.client.frames,
      anchors: saved)
    let pass = LayoutPass(space: space, screen: 1, layout: .stack, state: .init(), input: input)
    spaces.commit(pass)
    for tile in pass.placed { desktop.client.frames[tile.window] = tile.frame }
    let ordinary = desktop.client.frames
    let outcomes = [first, sibling].map { spaces.anchorOutcome(for: $0) }
    let requested = try #require(outcomes[0]?.width?.requested)

    func checkSuspension(_ split: CompareSplit, paired: Bool) {
      #expect(spaces.updateAnchor(of: name, change: .resized(.width), tracker: tracker) == false)
      #expect(
        spaces.updateAnchor(of: name, change: .preserve([.width, .height]), tracker: tracker)
          == false)
      #expect(spaces.anchors == saved)
      let left = spaces.anchorOutcome(for: first)?.width
      #expect(left?.requested == requested)
      #expect(left?.length == split.left.width)
      #expect(left?.constraint == .suspended)
      let right = spaces.anchorOutcome(for: sibling)
      if paired {
        #expect(right?.width?.constraint == .suspended)
        #expect(right?.height?.constraint == .suspended)
        #expect(right?.width?.length == split.right.width)
        #expect(right?.width?.origin == split.right.minX)
      } else {
        #expect(right == outcomes[1])
      }
    }

    let picker = try spaces.startComparison(focused: first, desktop: desktop)
    checkSuspension(picker, paired: false)
    let split = try spaces.selectComparison(sibling, desktop: desktop)
    #expect(desktop.client.frames[first] == split.left)
    #expect(desktop.client.frames[sibling] == split.right)
    #expect(split.left.width != requested)
    checkSuspension(split, paired: true)

    let moved = try spaces.resizeComparison(by: 40, desktop: desktop)
    #expect(moved.left.width > split.left.width)
    #expect(desktop.client.frames[first] == moved.left)
    checkSuspension(moved, paired: true)
    let stored = try desktop.store.load().spaces.flatMap(\.anchors)
    #expect(Dictionary(uniqueKeysWithValues: stored.map { ($0.window.id, $0.anchor) }) == saved)

    let ended = spaces.endComparison(.dismiss, desktop: desktop)
    #expect(ended)
    #expect(desktop.client.frames[first] == ordinary[first])
    #expect(desktop.client.frames[sibling] == ordinary[sibling])
    #expect([first, sibling].map { spaces.anchorOutcome(for: $0) } == outcomes)
    #expect(spaces.anchors == saved)
  }
}
