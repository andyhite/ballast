import AppKit
import BallastCore
import Testing

@testable import Ballast

@Suite struct WindowGeometryTests {
  @Test func rejectsUnrepresentableWindowNumbers() {
    #expect(WindowGeometry.frame(of: -1) == nil)
    #expect(WindowGeometry.frame(of: Int(UInt32.max) + 1) == nil)
  }

  private static let left = CGRect(x: -1920, y: -120, width: 1920, height: 1080)
  private static let right = CGRect(x: 0, y: 0, width: 2560, height: 1440)
  private static let displays: [(id: UInt32, frame: CGRect)] = [(1, right), (2, left)]

  private func window(
    _ pid: Int32, _ number: Int, _ frame: CGRect, layer: Int = 0, alpha: Double = 1,
    onScreen: Bool = true
  ) -> [String: Any] {
    [
      kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: number,
      kCGWindowLayer as String: layer, kCGWindowBounds as String: frame.dictionaryRepresentation,
      kCGWindowAlpha as String: alpha, kCGWindowIsOnscreen as String: onScreen,
    ]
  }

  private func snap(
    _ windows: [[String: Any]], front: pid_t? = 42, known: Set<WindowID> = [],
    forced: Set<pid_t> = []
  ) -> FullScreenSnapshot {
    WindowGeometry.snapshot(
      windows: windows, displays: Self.displays, front: front, known: known, forced: forced)
  }

  private let game = WindowID(pid: 42, number: 1)

  @Test func borderlessGameMustCoverADisplayAndBelongToTheFrontApp() {
    let maximized = Self.left.insetBy(dx: 0, dy: 24)
    #expect(snap([window(42, 1, Self.left)]).spaces == [game: 2])
    #expect(snap([window(42, 1, Self.left)]).focused == game)
    let palette = window(42, 2, Self.left.insetBy(dx: 400, dy: 300), layer: 3)
    #expect(snap([palette, window(42, 1, Self.left)]).spaces == [game: 2])
    #expect(snap([window(42, 1, Self.left)], front: 43).spaces.isEmpty)
    #expect(snap([window(42, 2, maximized), window(42, 1, Self.left)]).spaces.isEmpty)
    #expect(snap([window(42, 1, Self.left, alpha: 0)]).spaces.isEmpty)
    #expect(snap([window(42, 1, Self.left, layer: -1)]).spaces.isEmpty)
    #expect(snap([window(42, 1, Self.left, onScreen: false)]).spaces.isEmpty)
    #expect(snap([]).spaces.isEmpty)
  }

  @Test func knownGameSurvivesHidingButNotExitOrWindowing() {
    let hidden = [window(42, 1, Self.left, onScreen: false)]
    let s = snap(hidden, front: 7, known: [game])
    #expect(s.spaces == [game: 2] && s.visible.isEmpty && s.focused == nil)
    #expect(snap([], front: 7, known: [game]).spaces.isEmpty)
    #expect(snap([window(42, 1, Self.left.insetBy(dx: 0, dy: 24))], known: [game]).spaces.isEmpty)
  }

  @Test func visibilityIgnoresCoveredGamesAndOtherDisplayFocus() {
    let other = window(7, 9, Self.right)
    let covered = snap([other, window(42, 1, Self.right)], front: 7, known: [game])
    let secondGame = WindowID(pid: 7, number: 9)
    #expect(covered.visible == [secondGame] && covered.spaces == [game: 1, secondGame: 1])
    let editor = window(7, 9, Self.right.insetBy(dx: 100, dy: 100))
    let behind = snap([editor, window(42, 1, Self.right)], front: 7, known: [game])
    #expect(behind.visible.isEmpty && behind.spaces[game] == 1)
    #expect(behind.onScreen == [game])
    let launcher = window(42, 2, Self.right.insetBy(dx: 200, dy: 200))
    let background = snap([launcher, window(42, 1, Self.right)], known: [game])
    #expect(background.focused == nil && background.visible.isEmpty)
    let elsewhere = snap([other, window(42, 1, Self.left)], front: 7, known: [game])
    #expect(elsewhere.visible == [game, secondGame])
    #expect(elsewhere.spaces == [game: 2, secondGame: 1])
    let working = snap([editor, window(42, 1, Self.left)], front: 7, known: [game])
    #expect(working.visible == [game] && working.focused == nil)
  }

  @Test func backgroundWindowsAreNeverAdopted() {
    let s = snap([window(7, 9, Self.left), window(42, 1, Self.right)], front: 7)
    #expect(s.spaces == [WindowID(pid: 7, number: 9): 2])
    #expect(snap([window(42, 1, Self.left)], front: 7).spaces.isEmpty)
  }

  @Test func overrideAcceptsAnInsetWindowAndPicksItsDisplay() {
    let inset = Self.right.insetBy(dx: 0, dy: 40)
    #expect(snap([window(42, 1, inset)]).spaces.isEmpty)
    #expect(snap([window(42, 1, inset)], forced: [42]).spaces == [game: 1])
  }

  @Test func nativeOrExclusiveFullScreenAddsNothingNew() {
    #expect(WindowGeometry.suspendsManagement(spaceType: 4, presentation: [], captured: false))
    #expect(WindowGeometry.suspendsManagement(spaceType: 0, presentation: [], captured: true))
    #expect(
      WindowGeometry.suspendsManagement(spaceType: nil, presentation: .fullScreen, captured: false))
    #expect(
      !WindowGeometry.suspendsManagement(
        spaceType: 0, presentation: [.hideMenuBar, .hideDock], captured: false))
  }
}
