import CoreGraphics
import Testing

@testable import BallastCore

private let primary = WindowID(pid: 10, number: 1)
private let neighbor = WindowID(pid: 20, number: 1)
private let wide = WindowID(pid: 30, number: 1)
private let tall = WindowID(pid: 40, number: 1)
private let exact = CGRect(x: 0, y: 0, width: 1000, height: 820)

private func makeModel() -> SpaceModel {
  var model = SpaceModel(names: ["Work"])
  for id in [primary, neighbor, wide, tall] { model.adopt(id) }
  model.group(tall, with: wide)
  return model
}

private func stack(_ model: SpaceModel, _ bounds: CGRect, state: SpaceLayoutState = .init())
  -> LayoutPass
{
  let space = model.spaces[0]
  let input = LayoutInput(
    bounds: bounds, windows: space.windows,
    minimums: [
      primary: CGSize(width: 200, height: 100), neighbor: CGSize(width: 100, height: 400),
      wide: CGSize(width: 800, height: 100), tall: CGSize(width: 100, height: 420),
    ])
  return LayoutPass(
    space: space, screen: 1, role: .builtIn, layout: .stack, state: state, input: input)
}

@Suite struct StackGroupFitTests {
  @Test(arguments: [wide, tall])
  func mixedMinimumsFitExactlyAndOverflowAsOneTile(_ active: WindowID) {
    var model = makeModel()
    model.selectInGroup(active)
    let fit = stack(model, exact)
    #expect(fit.overflow.isEmpty)
    #expect(fit.placed.map(\.window) == [primary, neighbor, active])
    #expect(fit.placed.last?.frame == CGRect(x: 200, y: 400, width: 800, height: 420))
    for size in [CGSize(width: 999, height: 820), CGSize(width: 1000, height: 819)] {
      let bounds = CGRect(origin: .zero, size: size)
      let small = stack(model, bounds, state: fit.state)
      #expect(small.overflow == [active])
      #expect(small.placed.map(\.window) == [primary, neighbor])
      #expect(stack(model, exact, state: small.state).placed == fit.placed)
      var focused = model
      focused.focus(active)
      let reveal = stack(focused, bounds, state: small.state)
      #expect(reveal.overflow.isEmpty)
      #expect(reveal.raised == active)
      #expect(reveal.placed == small.placed + [WindowFrame(active, bounds)])
    }
  }

  @Test func filteredInputsNeverSubstituteAnInactiveSibling() {
    let space = makeModel().spaces[0]
    var input = LayoutInput(
      bounds: exact, windows: [primary, neighbor, tall],
      minimums: [wide: CGSize(width: 800, height: 40)])
    var state = SpaceLayoutState()
    let visible = state.arrange(input, in: space, focus: primary)
    #expect(visible.tiles.last?.window == tall)
    #expect(visible.tiles.last?.frame.width == 800)
    input.windows = [primary, neighbor, wide]
    let missing = state.arrange(input, in: space, focus: primary)
    #expect(missing.tiles.map(\.window) == [primary, neighbor])
    #expect(missing.overflow.isEmpty)
  }

  @Test func movingToANarrowDisplayAndBackPreservesTheGroup() throws {
    let fixture = SpaceTransitionTests()
    var (session, desktop) = try fixture.start()
    let windows = try #require(session.model.space(fixture.one)?.windows)
    session.model.adopt(tall, into: fixture.one)
    session.model.group(tall, with: windows[1])
    desktop.client.frames[tall] = desktop.client.frames[windows[1]]
    let model = session.model
    let narrow = CGRect(x: 1000, y: 0, width: 600, height: 800)
    desktop.screens[1] = ScreenArea(id: 20, frame: narrow, visible: narrow, primaryHeight: 800)
    let minimums = Dictionary(
      uniqueKeysWithValues: windows.map { ($0, CGSize(width: 350, height: 90)) })
    _ = try session.moveSpace(toDisplayOf: fixture.three, desktop: desktop, minimums: minimums)
      .get()
    #expect(session.model == model)
    #expect(session.overflowed == [tall])
    #expect(session.placedFrames[fixture.one]?.map(\.window) == [windows[0]])
    _ = try session.moveSpace(toDisplayOf: fixture.two, desktop: desktop, minimums: minimums).get()
    #expect(session.model == model)
    #expect(session.overflowed.isEmpty)
    #expect(session.placedFrames[fixture.one]?.map(\.window) == [windows[0], tall])
    let frame = try #require(desktop.client.frames[tall])
    #expect(desktop.screens[0].visible.contains(frame))
  }

  @Test func wholeSpaceFloatingSuspendsSizingButIndividualFloatDetaches() {
    var model = makeModel()
    model.group(neighbor, with: tall)
    model.focus(tall)
    let space = model.spaces[0]
    var input = LayoutInput(bounds: exact, windows: space.windows)
    for (index, id) in space.windows.enumerated() {
      input.frames[id] = CGRect(x: index * 80, y: index * 50, width: 400, height: 300)
    }
    let tiled = LayoutPass(
      space: space, screen: 1, role: .builtIn, layout: .track, state: SpaceLayoutState(),
      input: input
    ) { state, input in
      state.resize(tall, axis: .columns, by: 80, in: &input)
    }
    let floating = LayoutPass(
      space: space, screen: 1, role: .builtIn, layout: .floating, state: tiled.state,
      input: input)
    #expect(floating.placed == space.windows.map { WindowFrame($0, input.frames[$0]!) })
    #expect(floating.overflow.isEmpty)
    let back = LayoutPass(
      space: space, screen: 1, role: .builtIn, layout: .track, state: floating.state,
      input: input)
    #expect(back.placed == tiled.placed)
    #expect(back.state == tiled.state)
    model.setFloating(tall, true)
    let detached = model.spaces[0]
    input.windows = detached.windows
    input.floating = detached.floating
    let result = LayoutPass(
      space: detached, screen: 1, role: .builtIn, layout: .track, state: back.state,
      input: input)
    #expect(detached.stackGroups.first?.members == [wide, neighbor])
    #expect(result.placed.map(\.window) == [primary, neighbor, tall])
    #expect(result.placed.last?.frame == input.frames[tall])
  }
}
