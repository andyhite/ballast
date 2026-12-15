import BallastCore
import CoreGraphics
import Testing

private let editor = WindowID(pid: 20, number: 201)
private let terminal = WindowID(pid: 30, number: 301)
private let browser = WindowID(pid: 40, number: 401)

/// A window server stand-in: apps may enforce a minimum size, refuse to answer, or answer late.
private final class FakeClient: FrameClient {
  var frames: [WindowID: CGRect]
  var minimums: [WindowID: CGSize] = [:]
  var unresponsive: Set<Int32> = []
  var calls = 0
  var writes = 0

  init(_ frames: [WindowID: CGRect]) { self.frames = frames }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    calls += 1
    if unresponsive.contains(window.pid) { return .failure(.unresponsive) }
    guard let frame = frames[window] else { return .failure(.rejected) }
    return .success(frame)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    calls += 1
    writes += 1
    if unresponsive.contains(window.pid) { return .failure(.unresponsive) }
    let minimum = minimums[window] ?? .zero
    frames[window] = CGRect(
      origin: target.origin,
      size: CGSize(
        width: max(target.width, minimum.width), height: max(target.height, minimum.height)))
    return .success(())
  }
}

/// One Stack pass per screen, as the app runs it.
private func pass(
  _ applier: inout FrameApplier, _ client: FakeClient, screens: [ScreenArea],
  windows: [WindowID], now: Double = 0
) -> FrameReport {
  var report = FrameReport()
  let current = applier.read(windows, now: now, client: client, report: &report)
  for (index, screen) in screens.enumerated() {
    let members = windows.filter {
      current[$0].flatMap { ScreenArea.index(of: $0, in: screens) } == index
    }
    let arrangement = StackLayout.arrange(
      LayoutInput(bounds: screen.visible, windows: members, minimums: applier.learnedMinimums))
    applier.apply(
      arrangement.tiles, current: current, now: now, client: client, report: &report)
  }
  return report
}

@Suite struct ScreenAreaTests {
  // A 2560x1440 external left of a 1512x982 Retina laptop (primary), a 1920x1080 monitor
  // stacked above the laptop, all in Cocoa coordinates (y up from the primary's bottom-left).
  static let laptop = ScreenArea(
    id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visible: CGRect(x: 0, y: 70, width: 1512, height: 879), primaryHeight: 982)
  static let left = ScreenArea(
    id: 2, frame: CGRect(x: -2560, y: -200, width: 2560, height: 1440),
    visible: CGRect(x: -2560, y: -200, width: 2560, height: 1415), primaryHeight: 982)
  static let above = ScreenArea(
    id: 3, frame: CGRect(x: 0, y: 982, width: 1920, height: 1080),
    visible: CGRect(x: 0, y: 982, width: 1920, height: 1055), primaryHeight: 982)

  @Test func convertsCocoaToAccessibilityCoordinates() {
    // Primary: menu bar (33 pt) at the top, Dock (70 pt) at the bottom.
    #expect(Self.laptop.frame == CGRect(x: 0, y: 0, width: 1512, height: 982))
    #expect(Self.laptop.visible == CGRect(x: 0, y: 33, width: 1512, height: 879))
    // Left display hangs 200 pt below the primary: negative x, top at 982 - 1240 = -258.
    #expect(Self.left.frame == CGRect(x: -2560, y: -258, width: 2560, height: 1440))
    #expect(Self.left.visible == CGRect(x: -2560, y: -233, width: 2560, height: 1415))
    // Stacked above: entirely negative y.
    #expect(Self.above.frame == CGRect(x: 0, y: -1080, width: 1920, height: 1080))
    #expect(Self.above.visible == CGRect(x: 0, y: -1055, width: 1920, height: 1055))
  }

  @Test func windowsBelongToTheScreenTheyOverlapMost() {
    let screens = [Self.laptop, Self.left, Self.above]
    #expect(
      ScreenArea.index(of: CGRect(x: -400, y: 100, width: 600, height: 400), in: screens) == 1)
    #expect(
      ScreenArea.index(of: CGRect(x: 100, y: -500, width: 600, height: 400), in: screens) == 2)
    #expect(ScreenArea.index(of: CGRect(x: 100, y: 100, width: 600, height: 400), in: screens) == 0)
    // Fully off every screen: the nearest one (just right of the laptop's bottom-right).
    #expect(
      ScreenArea.index(of: CGRect(x: 1600, y: 800, width: 100, height: 100), in: screens) == 0)
    #expect(ScreenArea.index(of: .zero, in: []) == nil)
  }
}

@Suite struct FrameApplierTests {
  let screens = [ScreenAreaTests.laptop, ScreenAreaTests.left, ScreenAreaTests.above]

  @Test func tilesMoveAndResizeTogetherAndRetargetFromTheVerifiedFrame() throws {
    let start = CGRect(x: 40, y: 80, width: 600, height: 400)
    let goal = CGRect(x: 400, y: 20, width: 800, height: 700)
    let client = FakeClient([editor: start, terminal: goal])
    var applier = FrameApplier()
    var report = FrameReport()
    applier.apply(
      [WindowFrame(editor, goal), WindowFrame(terminal, start)], current: client.frames,
      now: 0, client: client, report: &report, animated: true)
    #expect(client.writes == 0)
    applier.advance(now: 0.04, client: client, report: &report)
    let middle = try #require(client.frames[editor])
    #expect(middle.minX > start.minX && middle.minX < goal.minX)
    #expect(middle.minY < start.minY && middle.minY > goal.minY)
    #expect(middle.width > start.width && middle.width < goal.width)
    #expect(middle.height > start.height && middle.height < goal.height)
    #expect(applier.note(editor, frame: middle) == .own)
    #expect(applier.destination(editor) == goal)
    applier.apply(
      [WindowFrame(editor, start)], current: client.frames, now: 0.04,
      client: client, report: &report, animated: true)
    applier.advance(now: 0.05, client: client, report: &report)
    let reversed = try #require(client.frames[editor])
    #expect(reversed.minX < middle.minX && reversed.minX > start.minX)
    let writes = client.writes
    applier.advance(now: 0.21, client: client, report: &report)
    #expect(client.writes == writes + 2)
    #expect(client.frames == [editor: start, terminal: start])
    #expect(!applier.isAnimating)
  }

  @Test func interruptionLeavesHandDragsAndHiddenWindowsAlone() {
    let start = CGRect(x: 200, y: 100, width: 600, height: 400)
    let client = FakeClient([editor: start, terminal: start, browser: start])
    var applier = FrameApplier()
    var report = FrameReport()
    applier.apply(
      [editor, terminal, browser].map { WindowFrame($0, ScreenAreaTests.laptop.visible) },
      current: client.frames, now: 0, client: client, report: &report, animated: true)
    applier.advance(now: 0.02, client: client, report: &report)
    let moved = start.offsetBy(dx: 75, dy: 0)
    client.frames[editor] = moved
    #expect(applier.note(editor, frame: moved) == .user)
    applier.forget(browser)
    let writes = client.writes
    applier.advance(now: 0.3, client: client, report: &report) { $0 != terminal }
    #expect(client.writes == writes)
    #expect(client.frames[editor] == moved)
    #expect(!applier.isAnimating)
  }

  @Test func reduceMotionSettlesExistingMovesAndSkipsNewOnes() {
    let start = CGRect(x: 200, y: 100, width: 600, height: 400)
    let goal = ScreenAreaTests.laptop.visible
    let client = FakeClient([editor: start])
    var applier = FrameApplier()
    var report = FrameReport()
    applier.apply(
      [WindowFrame(editor, goal)], current: client.frames, now: 0, client: client, report: &report,
      animated: true)
    applier.advance(now: 0.01, client: client, report: &report, finish: true)
    #expect(client.frames[editor] == goal && !applier.isAnimating)
    applier.apply(
      [WindowFrame(editor, start)], current: client.frames, now: 0.02, client: client,
      report: &report, animated: false)
    #expect(client.frames[editor] == start && client.writes == 2)
  }

  @Test func animatedClampsAndTimeoutsSettleWithoutRepeatedWrites() {
    let start = CGRect(x: 0, y: 0, width: 1000, height: 700)
    let goal = CGRect(x: 20, y: 0, width: 300, height: 700)
    let client = FakeClient([editor: start, terminal: start])
    client.minimums[editor] = CGSize(width: 900, height: 0)
    client.unresponsive = [terminal.pid]
    var applier = FrameApplier()
    var report = FrameReport()
    let tiles = [editor, terminal].map { WindowFrame($0, goal) }
    applier.apply(
      tiles, current: client.frames, now: 0, client: client, report: &report, animated: true)
    applier.advance(now: 0.08, client: client, report: &report)
    #expect(!applier.isAnimating)
    #expect(applier.learnedMinimums[editor]?.width == 900)
    #expect(report.outcomes[terminal] == .failed(.unresponsive))
    let calls = client.calls
    applier.apply(
      tiles, current: client.frames, now: 1, client: client, report: &report, animated: true)
    #expect(!applier.isAnimating && client.calls == calls)
  }

  @Test func tilesAcrossNegativeAndStackedDisplaysThenWritesNothing() {
    let client = FakeClient([
      editor: CGRect(x: 100, y: 100, width: 500, height: 400),
      terminal: CGRect(x: -900, y: 0, width: 500, height: 400),
      browser: CGRect(x: 200, y: -700, width: 800, height: 600),
    ])
    var applier = FrameApplier()
    let first = pass(&applier, client, screens: screens, windows: [editor, terminal, browser])
    #expect(first.count { $0 == .moved } == 3)
    #expect(client.frames[editor] == ScreenAreaTests.laptop.visible)
    #expect(client.frames[terminal] == ScreenAreaTests.left.visible)
    #expect(client.frames[browser] == ScreenAreaTests.above.visible)

    let writes = client.writes
    let second = pass(&applier, client, screens: screens, windows: [editor, terminal, browser])
    #expect(second.writes == 0)
    #expect(client.writes == writes)
    #expect(second.count { $0 == .unchanged } == 3)
  }

  @Test func changingTheGapByOnePointMovesTheTileOnce() {
    let frame = CGRect(x: 20, y: 40, width: 600, height: 400)
    let client = FakeClient([editor: frame])
    let goal = frame.offsetBy(dx: 1, dy: 0)
    var applier = FrameApplier()
    var report = FrameReport()
    for _ in 0..<2 {
      applier.apply(
        [WindowFrame(editor, goal)], current: client.frames, now: 0, client: client,
        report: &report)
    }
    #expect(client.frames[editor] == goal)
    #expect(report.writes == 1)
  }

  @Test func minimumSizeAppConvergesWithoutALoop() {
    let client = FakeClient([
      editor: CGRect(x: 100, y: 100, width: 500, height: 400),
      terminal: CGRect(x: 200, y: 200, width: 500, height: 400),
    ])
    client.minimums[terminal] = CGSize(width: 900, height: 300)
    var applier = FrameApplier()
    var reports: [FrameReport] = []
    for _ in 0..<4 {
      reports.append(pass(&applier, client, screens: screens, windows: [editor, terminal]))
    }
    // First pass: the terminal clamps after the bounded retries and its size is learned.
    #expect(
      reports[0].outcomes[terminal] == .clamped(CGRect(x: 756, y: 33, width: 900, height: 879)))
    #expect(applier.learnedMinimums[terminal] == CGSize(width: 900, height: 0))
    #expect(reports[0].writes <= 1 + FrameApplier.maxAttempts)
    // Second pass reflows around the learned minimum; afterwards nothing is written.
    #expect(reports[1].count { $0 == .moved } == 2)
    #expect(client.frames[terminal] == CGRect(x: 612, y: 33, width: 900, height: 879))
    #expect(client.frames[editor] == CGRect(x: 0, y: 33, width: 612, height: 879))
    #expect(reports[2].writes == 0)
    #expect(reports[3].writes == 0)
  }

  @Test func clampedTargetIsNotFoughtOnLaterPasses() {
    // The app can never reach the layout's frame (it is wider than the display).
    let client = FakeClient([editor: CGRect(x: 100, y: 100, width: 500, height: 400)])
    client.minimums[editor] = CGSize(width: 2000, height: 0)
    var applier = FrameApplier()
    let first = pass(&applier, client, screens: [ScreenAreaTests.laptop], windows: [editor])
    #expect(first.writes == FrameApplier.maxAttempts)
    for _ in 0..<3 {
      #expect(
        pass(&applier, client, screens: [ScreenAreaTests.laptop], windows: [editor]).writes == 0)
    }
  }

  @Test func unresponsiveAppIsAskedOncePerPassAndRecovers() {
    let client = FakeClient([
      editor: CGRect(x: 100, y: 100, width: 500, height: 400),
      WindowID(pid: 20, number: 202): CGRect(x: 120, y: 120, width: 500, height: 400),
      terminal: CGRect(x: 200, y: 200, width: 500, height: 400),
    ])
    let windows = [editor, WindowID(pid: 20, number: 202), terminal]
    client.unresponsive = [20]
    var applier = FrameApplier()
    let stalled = pass(&applier, client, screens: screens, windows: windows, now: 0)
    // One timed-out call for pid 20, then its other window is skipped; the terminal still tiles.
    #expect(client.calls == 1 + 1 + 1 + 1)  // editor read, terminal read, write, readback
    #expect(stalled.outcomes[editor] == .failed(.unresponsive))
    #expect(stalled.outcomes[WindowID(pid: 20, number: 202)] == .failed(.unresponsive))
    #expect(stalled.outcomes[terminal] == .moved)

    // Still cooling down: no calls to pid 20 at all.
    client.calls = 0
    client.unresponsive = []
    _ = pass(&applier, client, screens: screens, windows: windows, now: 1)
    #expect(client.calls == 1)  // terminal read only

    // After the cooldown the failed moves are retried and succeed; the terminal makes room.
    let recovered = pass(
      &applier, client, screens: screens, windows: windows, now: FrameApplier.cooldown + 1)
    #expect(recovered.outcomes.count == 3)
    #expect(recovered.outcomes.values.allSatisfy { $0 == .moved })
  }

  @Test func distinguishesOwnWritesFromHandDrags() {
    let client = FakeClient([editor: CGRect(x: 100, y: 100, width: 500, height: 400)])
    var applier = FrameApplier()
    _ = pass(&applier, client, screens: [ScreenAreaTests.laptop], windows: [editor])
    let tiled = ScreenAreaTests.laptop.visible
    // Notifications caused by Ballast's own write report the frame it verified.
    #expect(applier.note(editor, frame: tiled) == .own)
    #expect(applier.note(editor, frame: tiled.offsetBy(dx: 0.5, dy: 0)) == .own)
    // The user drags it away.
    #expect(applier.note(editor, frame: CGRect(x: 300, y: 300, width: 500, height: 400)) == .user)
    #expect(applier.note(editor, frame: tiled) == .user)
  }
}
