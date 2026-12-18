import BallastCore
import CoreGraphics
import Testing

@Suite struct MotionCadenceTests {
  private let start = CGRect(x: 0, y: 0, width: 300, height: 200)
  private let first = WindowID(pid: 20, number: 1)
  private let second = WindowID(pid: 20, number: 2)

  private func arrange(
    _ window: WindowID, hz: Int, motion: inout FrameApplier, client: ScriptedClient
  ) throws -> CGRect {
    let bounds = CGRect(x: 0, y: 0, width: 1500, height: 900)
    let screen = ScreenArea(
      id: UInt32(window.number), frame: bounds, visible: bounds, primaryHeight: bounds.height,
      maximumFramesPerSecond: hz)
    var model = SpaceModel(names: ["Work"])
    model.adopt(window)
    let space = try #require(model.space(model.focusedSpace))
    let pass = LayoutPass(
      space: space, screen: screen.id, role: .builtIn, layout: .monocle, state: .init(),
      input: LayoutInput(bounds: bounds, windows: [window], frames: client.frames))
    var report = FrameReport()
    _ = motion.apply(
      pass, current: client.frames, now: 0, client: client, report: &report, animated: true,
      screens: [screen])
    return try #require(pass.placed.first?.frame)
  }

  @Test func mixedDisplaysSampleAtTheirOwnRatesWithoutCatchUp() throws {
    let client = ScriptedClient([first: start, second: start])
    var motion = FrameApplier()
    let slow = try arrange(first, hz: 60, motion: &motion, client: client)
    #expect(motion.motionInterval == 1.0 / 60)
    let fast = try arrange(second, hz: 120, motion: &motion, client: client)
    let interval = try #require(motion.motionInterval)
    #expect(interval == 1.0 / 120)
    var report = FrameReport()
    var probes = 0
    for tick in 1...8 {
      motion.advance(now: Double(tick) * interval, client: client, report: &report) { _ in
        probes += 1
        return true
      }
    }
    #expect(client.moved.filter { $0 == first }.count == 4)
    #expect(client.moved.filter { $0 == second }.count == 8)
    #expect(probes == 12)
    motion.advance(now: 0.3, client: client, report: &report)
    #expect(report.writes == 14 && motion.motionInterval == nil)
    #expect(client.frames == [first: slow, second: fast])
  }

  @Test(arguments: [false, true])
  func blockingAXWorkDropsObsoleteSamples(duringEligibility: Bool) throws {
    let client = ScriptedClient([first: start, second: start])
    var motion = FrameApplier()
    let goal = try arrange(first, hz: 144, motion: &motion, client: client)
    _ = try arrange(second, hz: 144, motion: &motion, client: client)
    #expect(motion.motionInterval == 1.0 / 144)
    var now = 0.02
    if !duringEligibility { client.onWrite = { _ in now = 0.2 } }
    var report = FrameReport()
    motion.advance(now: now, client: client, report: &report) { _ in
      if duringEligibility { now = 0.2 }
      return true
    }
    let order = client.moved
    try #require(order.count == 2)
    #expect(client.frames[order[1]] == goal)
    #expect(motion.applied(order[1]) == goal)
    #expect(motion.isAnimating == !duringEligibility)
    motion.advance(now: now, client: client, report: &report)
    #expect(!motion.isAnimating && report.writes == (duringEligibility ? 2 : 3))
    #expect(client.frames[order[0]] == goal)
  }

  @Test func unchangedSampleSkipsEligibilityButFinalPointReachesTheRing() throws {
    let client = ScriptedClient([first: start])
    let goal = start.offsetBy(dx: 2, dy: 0)
    var motion = FrameApplier()
    var report = FrameReport()
    motion.apply(
      [WindowFrame(first, goal)], current: client.frames, now: 0, client: client,
      report: &report, animated: true)
    motion.advance(now: 0.001, client: client, report: &report) { _ in
      Issue.record("Rounded start frame should not probe eligibility")
      return false
    }
    #expect(motion.isAnimating && report.writes == 0)
    var ring = FocusRingTracking()
    for (time, offset) in [(0.04, 1.0), (0.2, 2.0)] {
      motion.advance(now: time, client: client, report: &report)
      let verified = try #require(motion.applied(first))
      _ = ring.show(WindowFrame(first, verified), destination: nil)
      #expect(ring.beginRender().0?.frame == start.offsetBy(dx: offset, dy: 0))
      #expect(verified == client.frames[first])
    }
    #expect(!motion.isAnimating && report.writes == 2 && report.outcomes[first] == .moved)
  }
}
