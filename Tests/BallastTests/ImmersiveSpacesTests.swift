import BallastCore
import CoreGraphics
import Testing

@testable import Ballast

@Suite struct ImmersiveSpacesTests {
  private let game = WindowID(pid: 19, number: 6)
  private let ids = SpaceModel(names: ["One", "Two", "External"]).spaceOrder
  private var spaces: [SpaceSummary] {
    ids.enumerated().map { index, id in
      SpaceSummary(
        id: id, name: "Space", screen: index == 2 ? 2 : 1, shown: index != 0,
        focused: index == 1, layout: .stack)
    }
  }

  private var displays: [ScreenArea] {
    [UInt32(1), 2].map { id in
      let frame = CGRect(x: Int(id - 1) * 1000, y: 0, width: 1000, height: 800)
      return ScreenArea(id: id, frame: frame, visible: frame, primaryHeight: 800)
    }
  }

  @Test func gameIsLastOnItsOwnDisplayAndKeepsItsReturnPath() {
    var sessions = ImmersiveSpaces()
    func route(_ action: WindowAction) -> ImmersiveSpaces.Route {
      sessions.route(action, spaces: spaces, screens: displays)
    }
    var snapshot = FullScreenSnapshot(
      suspended: false, spaces: [game: 1], focused: game, visible: [game])
    sessions.update(snapshot, spaces: spaces) { _ in "Game" }
    #expect(sessions.covering(1) == game)
    #expect(sessions.covering(2) == nil)
    #expect(route(.showSpaceBefore) == .desktop(ids[1], hiding: [game]))
    #expect(route(.showSpaceAfter) == .unavailable)
    #expect(route(.showPreviousSpace) == .desktop(ids[1], hiding: [game]))
    #expect(route(.showSpaceAt(0)) == .desktop(ids[0], hiding: [game]))
    #expect(route(.focusDisplay(.right)) == .desktop(ids[2], hiding: []))
    #expect(route(.showSpace(ids[2])) == .desktop(ids[2], hiding: []))
    #expect(route(.toggleFloat) == .unavailable)
    snapshot.focused = nil
    snapshot.visible = []
    sessions.update(snapshot, spaces: spaces) { _ in "Game" }
    #expect(sessions.covering(1) == nil)
    #expect(route(.showSpaceAfter) == .game(game))
    #expect(route(.showPreviousSpace) == .game(game))
    #expect(route(.toggleFloat) == .ordinary)
    sessions.desktopChanged()
    #expect(route(.showPreviousSpace) == .ordinary)
    snapshot.spaces = [:]
    sessions.update(snapshot, spaces: spaces) { _ in "Game" }
    #expect(sessions.entries.isEmpty)
    #expect(route(.showSpaceAfter) == .ordinary)
  }

  @Test func gameBehindAnotherWindowCannotFollowDesktopSwitches() {
    var sessions = ImmersiveSpaces()
    let snapshot = FullScreenSnapshot(
      suspended: false, spaces: [game: 1], focused: nil, onScreen: [game])
    sessions.update(snapshot, spaces: spaces) { _ in "Game" }
    #expect(sessions.covering(1) == nil)
    #expect(
      sessions.route(.showSpace(ids[0]), spaces: spaces, screens: displays)
        == .desktop(ids[0], hiding: [game]))
    #expect(sessions.gamesToHide(on: 2).isEmpty)
  }

  @Test func hiddenGameRemainsSelectableWhenItsRenderSurfaceDisappears() {
    var sessions = ImmersiveSpaces()
    let active = FullScreenSnapshot(
      suspended: false, spaces: [game: 1], focused: game, visible: [game])
    sessions.update(active, spaces: spaces) { _ in "Game" }
    let missing = FullScreenSnapshot(suspended: false, spaces: [:], focused: nil)
    sessions.update(missing, spaces: spaces, hidden: [game]) { _ in "Unknown" }
    #expect(sessions.entries.first?.name == "Game")
    #expect(sessions.gamesToHide(on: 1).isEmpty)
    #expect(sessions.route(.showPreviousSpace, spaces: spaces, screens: displays) == .game(game))
    sessions.update(active, spaces: spaces) { _ in "Game" }
    #expect(sessions.focused == game && sessions.covering(1) == game)
    sessions.update(missing, spaces: spaces) { _ in "Unknown" }
    #expect(sessions.entries.isEmpty)
  }

  @Test func anotherDisplayKeepsNormalCommandsWhileGameIsVisible() {
    var sessions = ImmersiveSpaces()
    let snapshot = FullScreenSnapshot(
      suspended: false, spaces: [game: 2], focused: nil, visible: [game])
    sessions.update(snapshot, spaces: spaces) { _ in "Game" }
    #expect(sessions.route(.focusDisplay(.right), spaces: spaces, screens: displays) == .game(game))
    #expect(sessions.route(.toggleFloat, spaces: spaces, screens: displays) == .ordinary)
    #expect(sessions.route(.showSpaceAfter, spaces: spaces, screens: displays) == .ordinary)
    #expect(sessions.covering(1) == nil)
    #expect(sessions.covering(2) == game)
  }

  @Test func onlyNavigationKeysRemainRegisteredForGames() {
    #expect(WindowAction.showSpace(ids[0]).navigatesSpaces)
    #expect(WindowAction.showPreviousSpace.navigatesSpaces)
    #expect(WindowAction.focusDisplay(.right).navigatesSpaces)
    #expect(!WindowAction.send(to: ids[0], follow: true).navigatesSpaces)
    #expect(!WindowAction.toggleTiling.navigatesSpaces)
    #expect(!WindowAction.resize(.columns, by: 20).navigatesSpaces)
  }
}
