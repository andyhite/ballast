import BallastCore
import CoreGraphics
import Testing

private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let bars = EdgeInsets(top: 30, bottom: 40)

private func windows(_ count: Int) -> [WindowID] {
  (0..<count).map { WindowID(pid: 300, number: $0) }
}

/// One Space holding `count` windows in order.
private func model(_ count: Int) -> (SpaceModel, SpaceID, [WindowID]) {
  var model = SpaceModel(names: ["Main"])
  let id = model.focusedSpace
  let all = windows(count)
  for w in all { model.adopt(w) }
  return (model, id, all)
}

private func input(_ model: SpaceModel, _ id: SpaceID, gap: CGFloat = 8) -> LayoutInput {
  let space = model.space(id)!
  return LayoutInput(
    bounds: laptop, reserved: bars, gap: gap, windows: space.windows, floating: space.floating)
}

/// Moves focus the way the app would: record it in the model, tell the state.
private func focus(_ w: WindowID, _ model: inout SpaceModel, _ state: inout SpaceLayoutState) {
  model.focus(w)
  state.focusChanged(to: w)
}

@Suite struct MonocleTests {
  @Test func enterFromResizedStackChangeFocusAndExit() {
    var (m, id, w) = model(4)
    var state = SpaceLayoutState(layout: .stack, primaryRatio: 0.3)
    focus(w[2], &m, &state)
    let before = state.arrange(input(m, id), focus: m.focusTarget)
    #expect(before.tiles.count == 4)
    let orderBefore = m.space(id)!.windows

    state.toggleMonocle()
    #expect(state.isMonocle)
    let shown = state.arrange(input(m, id), focus: m.focusTarget)
    #expect(shown.tiles == [WindowFrame(w[2], shown.workArea)], "current tile must be frontmost")
    #expect(shown.raised == w[2])
    #expect(shown.overflow == [w[0], w[1], w[3]])
    expectUsable(shown, input(m, id))

    let tiled = input(m, id).tiled
    focus(MonocleLayout.step(from: m.focusTarget, by: 1, in: tiled)!, &m, &state)
    #expect(state.arrange(input(m, id), focus: m.focusTarget).tiles.map(\.window) == [w[3]])
    focus(MonocleLayout.step(from: m.focusTarget, by: -1, in: tiled)!, &m, &state)
    focus(MonocleLayout.step(from: m.focusTarget, by: -1, in: tiled)!, &m, &state)
    #expect(m.focusTarget == w[1])

    state.toggleMonocle()
    #expect(state.layout == .stack)
    #expect(state.primaryRatio == 0.3)
    #expect(m.space(id)!.windows == orderBefore, "Monocle must not reorder")
    let after = state.arrange(input(m, id), focus: m.focusTarget)
    #expect(after == before, "Stack sizes must come back exactly")
    #expect(m.focusTarget == w[1], "focus stays where Monocle moved it")
    #expect(after.tiles.map(\.window).contains(w[1]))
  }

  @Test func stepWrapsOverSpaceOrder() {
    let w = windows(3)
    #expect(MonocleLayout.step(from: w[2], by: 1, in: w) == w[0])
    #expect(MonocleLayout.step(from: w[0], by: -1, in: w) == w[2])
    #expect(MonocleLayout.step(from: nil, by: 1, in: w) == w[0])
    #expect(MonocleLayout.step(from: nil, by: -1, in: w) == w[2])
    #expect(MonocleLayout.step(from: w[0], by: 1, in: []) == nil)
  }

  /// Tiles A, B, C and a float F. Focusing F keeps the most recently focused tile under it,
  /// with F in front; closing that tile falls back to the next most recent, then Space order.
  @Test func aFocusedFloatStaysInFrontOfTheRecentTile() {
    var (m, id, w) = model(4)
    let (a, f, b, c) = (w[0], w[1], w[2], w[3])
    m.setFloating(f, true)
    var state = SpaceLayoutState()
    state.toggleMonocle()
    func shown() -> Arrangement {
      state.arrange(input(m, id), focus: m.focusTarget, recency: m.space(id)!.recency)
    }
    let order = m.space(id)!.windows

    // Never focused: Space order picks the tile.
    focus(f, &m, &state)
    #expect(shown().tiles.map(\.window) == [a])
    #expect(shown().raised == f)

    focus(b, &m, &state)
    #expect(shown().raised == b)
    focus(f, &m, &state)
    let r = shown()
    #expect(r.tiles.map(\.window) == [b], "B stays under the focused float")
    #expect(r.floats.map(\.window) == [f])
    #expect(r.raised == f, "the focused float stays in front")
    #expect(r.overflow == [a, c])
    #expect(shown() == r, "a repeat pass changes nothing")

    focus(c, &m, &state)
    focus(a, &m, &state)
    focus(f, &m, &state)
    #expect(shown().tiles.map(\.window) == [a])
    m.remove(a)
    #expect(shown().tiles.map(\.window) == [c], "falls back to the next most recent tile")
    #expect(shown().raised == f)
    m.remove(c)
    #expect(shown().tiles.map(\.window) == [b])
    #expect(m.space(id)!.windows == order.filter { $0 != a && $0 != c }, "order is untouched")
    #expect(MonocleLayout.step(from: b, by: 1, in: input(m, id).tiled) == b)
  }

  @Test func closingTheActiveWindow() {
    var (m, id, w) = model(4)
    var state = SpaceLayoutState(layout: .stack, primaryRatio: 0.4)
    focus(w[0], &m, &state)
    focus(w[2], &m, &state)
    state.toggleMonocle()

    m.remove(w[2])
    state.focusChanged(to: m.focusTarget)
    #expect(m.focusTarget == w[0], "falls back to the most recently focused window")
    let shown = state.arrange(input(m, id), focus: m.focusTarget)
    #expect(shown.tiles.map(\.window) == [w[0]])
    #expect(shown.overflow == [w[1], w[3]])

    state.toggleMonocle()
    #expect(m.space(id)!.windows == [w[0], w[1], w[3]])
    #expect(state.arrange(input(m, id), focus: m.focusTarget).tiles.count == 3)
    #expect(state.primaryRatio == 0.4)

    // Closing the last window leaves an empty Monocle, not a crash.
    state.toggleMonocle()
    for gone in [w[0], w[1], w[3]] { m.remove(gone) }
    #expect(state.arrange(input(m, id), focus: m.focusTarget).tiles.isEmpty)
  }

  @Test func switchingSetupsKeepsMonocleAndSavesNothing() {
    var (m, id, w) = model(3)
    let docked = DisplaySetup(hasBuiltIn: true, externalCount: 1)
    let alone = DisplaySetup(hasBuiltIn: true, externalCount: 0)
    let saved: [DisplaySetup: SetupMapping] = [
      alone: SetupMapping(assignments: [id: SpaceAssignment(role: .builtIn, layout: .stack)]),
      docked: SetupMapping(assignments: [id: SpaceAssignment(role: .external(1), layout: .grid)]),
    ]
    let savedBefore = saved
    func resolved(_ setup: DisplaySetup) -> ResolvedSpace {
      SpaceMapper.resolve(
        setup: setup, spaceOrder: m.spaceOrder, focused: m.focusedSpace, saved: saved[setup]
      ).spaces[id]!
    }

    var state = SpaceLayoutState(layout: resolved(alone).layout, primaryRatio: 0.35)
    focus(w[1], &m, &state)
    state.toggleMonocle()

    state.setupChanged(resolved(docked))
    #expect(state.isMonocle, "a session Monocle outlives a setup change")
    #expect(state.arrange(input(m, id), focus: m.focusTarget).tiles.map(\.window) == [w[1]])
    state.setupChanged(resolved(alone))
    state.setupChanged(resolved(docked))

    state.toggleMonocle()
    #expect(state.layout == .stack, "leaving returns to the layout it was toggled from")
    #expect(state.primaryRatio == 0.35)
    state.setupChanged(resolved(docked))
    #expect(state.layout == .grid, "an untouched Space follows the setup's saved layout")
    #expect(m.space(id)!.windows == w)
    #expect(saved == savedBefore, "no session action may save a layout")
  }

  @Test func monocleAssignedBySetupLeavesForStack() {
    var state = SpaceLayoutState(layout: .monocle)
    state.toggleMonocle()
    #expect(state.layout == .stack)
  }

  @Test func maximizeEnlargesOneWindowWithoutChangingLayout() {
    var (m, id, w) = model(3)
    var state = SpaceLayoutState(layout: .stack, primaryRatio: 0.4)
    focus(w[1], &m, &state)
    let plain = state.arrange(input(m, id), focus: m.focusTarget)

    state.toggleMaximize(w[1])
    let big = state.arrange(input(m, id), focus: m.focusTarget)
    #expect(state.layout == .stack && !state.isMonocle)
    #expect(big.tiles.first { $0.window == w[1] }?.frame == big.workArea)
    #expect(big.raised == w[1])
    #expect(big.tiles.filter { $0.window != w[1] } == plain.tiles.filter { $0.window != w[1] })
    #expect(big.tiles.map(\.window) == plain.tiles.map(\.window), "order is untouched")

    state.toggleMaximize(w[1])
    #expect(state.arrange(input(m, id), focus: m.focusTarget) == plain)
  }

  @Test func maximizeClearsWhenAnotherTileGainsFocus() {
    var (m, id, w) = model(3)
    var state = SpaceLayoutState()
    focus(w[0], &m, &state)
    let plain = state.arrange(input(m, id), focus: m.focusTarget)

    state.toggleMaximize(w[0])
    focus(w[0], &m, &state)
    #expect(state.maximized == w[0], "refocusing the same window keeps it enlarged")

    focus(w[2], &m, &state)
    #expect(state.maximized == nil)
    #expect(state.arrange(input(m, id), focus: m.focusTarget) == plain)
  }

  @Test func monocleAndMaximizeDoNotMix() {
    let (m, id, w) = model(2)
    var state = SpaceLayoutState()
    state.toggleMaximize(w[0])
    state.toggleMonocle()
    #expect(state.maximized == nil, "entering Monocle ends the maximize")
    state.toggleMaximize(w[0])
    #expect(state.maximized == nil, "Monocle ignores maximize")
    state.toggleMonocle()
    #expect(state.arrange(input(m, id), focus: w[0]).raised == nil)
  }

  @Test func bothBarsStayAccessible() {
    let (m, id, w) = model(3)
    let i = input(m, id, gap: 0)
    var state = SpaceLayoutState()
    let bounds = i.bounds
    let usable = CGRect(
      x: bounds.minX, y: bounds.minY + bars.top, width: bounds.width,
      height: bounds.height - bars.top - bars.bottom)

    state.toggleMonocle()
    let mono = state.arrange(i, focus: w[0])
    #expect(mono.workArea == usable)
    #expect(mono.tiles.map(\.frame) == [usable])

    state.toggleMonocle()
    state.toggleMaximize(w[2])
    let big = state.arrange(i, focus: w[2])
    #expect(big.tiles.first { $0.window == w[2] }?.frame == usable)
    #expect(usable.minY >= bars.top && usable.maxY <= bounds.maxY - bars.bottom)
  }
}
