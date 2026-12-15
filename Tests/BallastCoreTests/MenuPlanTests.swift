import BallastCore
import Testing

private let ids = SpaceModel(names: ["One", "Two"]).spaceOrder

private func space(_ i: Int, focused: Bool = false, screen: UInt32 = 1, layout: LayoutName = .stack)
  -> SpaceSummary
{
  SpaceSummary(
    id: ids[i], name: ["One", "Two"][i], screen: screen, shown: focused, focused: focused,
    layout: layout)
}

private func window(
  _ number: Int, in i: Int, active: Bool = false, floating: Bool = false, maximized: Bool = false
) -> WindowSummary {
  WindowSummary(
    id: WindowID(pid: 1, number: number), app: "Safari", space: ids[i], active: active,
    floating: floating, maximized: maximized)
}

@Suite struct MenuPlanTests {
  @Test func menuBarFollowsTheFocusedDisplayEvenWithoutWindows() {
    let other = SpaceSummary(
      id: ids[0], name: "One", screen: 1, shown: true, focused: false, layout: .stack)
    #expect([other].menuBarLayoutTitle == nil)
    #expect([other, space(1, focused: true, screen: 2, layout: .bsp)].menuBarLayoutTitle == "BSP")
    #expect([space(0, focused: true), space(1, screen: 2)].menuBarLayoutTitle == "Stack")
  }

  @Test func noFocusTargetOffersNoWindowActions() {
    let spaces = [space(0, focused: true), space(1)]
    #expect(WindowMenu(spaces: spaces, windows: []) == nil)
    // The other Space's focus target is not the focused Space's.
    #expect(WindowMenu(spaces: spaces, windows: [window(1, in: 1, active: true)]) == nil)
  }

  @Test func togglesNameTheActionAvailableNow() throws {
    let spaces = [space(0, focused: true)]
    let tiled = try #require(WindowMenu(spaces: spaces, windows: [window(1, in: 0, active: true)]))
    #expect(tiled.floatTitle == "Float Window")
    #expect(tiled.maximizeTitle == "Maximize Window")
    let floated = try #require(
      WindowMenu(
        spaces: spaces, windows: [window(1, in: 0, active: true, floating: true, maximized: true)]))
    #expect(floated.floatTitle == "Tile Window")
    #expect(floated.maximizeTitle == "Restore Window Size")
  }

  @Test func trackCommandsShowOnlyInTrack() throws {
    let windows = [window(1, in: 0, active: true)]
    let stack = try #require(WindowMenu(spaces: [space(0, focused: true)], windows: windows))
    let track = try #require(
      WindowMenu(spaces: [space(0, focused: true, layout: .track)], windows: windows))
    #expect(!stack.showsTrack)
    #expect(track.showsTrack)
  }

  @Test func swapNeedsTiles() throws {
    let tiled = [window(1, in: 0, active: true)]
    let floated = [window(1, in: 0, active: true, floating: true)]
    #expect(try #require(WindowMenu(spaces: [space(0, focused: true)], windows: tiled)).showsSwap)
    #expect(
      try !#require(WindowMenu(spaces: [space(0, focused: true)], windows: floated)).showsSwap)
    let floatingLayout = [space(0, focused: true, layout: .floating)]
    #expect(try !#require(WindowMenu(spaces: floatingLayout, windows: tiled)).showsSwap)
  }

  @Test func swapMainNeedsASecondaryStackTile() throws {
    let stack = [space(0, focused: true)]
    var windows = [window(1, in: 0, floating: true), window(2, in: 0, active: true)]
    #expect(try !#require(WindowMenu(spaces: stack, windows: windows)).showsSwapMain)
    windows.insert(window(3, in: 0), at: 1)
    #expect(try #require(WindowMenu(spaces: stack, windows: windows)).showsSwapMain)
    let grid = [space(0, focused: true, layout: .grid)]
    #expect(try !#require(WindowMenu(spaces: grid, windows: windows)).showsSwapMain)
  }

  @Test func sendsToOtherSpacesAndShowsDisplaysOnlyWithSeveral() throws {
    let windows = [window(1, in: 0, active: true)]
    let one = try #require(
      WindowMenu(spaces: [space(0, focused: true), space(1)], windows: windows))
    #expect(one.sendTargets.map(\.name) == ["Two"])
    #expect(!one.multipleDisplays)
    let two = try #require(
      WindowMenu(spaces: [space(0, focused: true), space(1, screen: 2)], windows: windows))
    #expect(two.multipleDisplays)
  }
}
