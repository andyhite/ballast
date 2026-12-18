import BallastCore
import CoreGraphics
import Testing

/// Baseline counts of scripted requests, taken before any optimization. They are printed, not
/// pinned: later changes compare the printed lines, while the asserts check behavior.
@Suite struct LayoutBaselineTests {
  @Test func twoDisplaySwitchWithPlacementAndUnchangedSecondDisplay() throws {
    let fixture = SpaceTransitionTests()
    var (session, original) = try fixture.start()
    let base = original.client
    let desktop = TestDesktop(
      GatedClient(base, gate: OwnerGate(clock: { 0 })), screens: original.screens)
    let client = desktop.client
    let second = WindowID(pid: 30, number: 1)  // alone on the external display, Space three
    let before = try #require(base.frames[second])
    let space = try #require(session.model.space(fixture.two))
    let trace = InteractionTrace(record: { _ in })
    let moved = base.moved.count

    let result = try trace.measure(.spaceSwitch) {
      let result = try session.show(fixture.two, raise: false, desktop: desktop).get()

      // Placement of the revealed Space, then a refresh of the untouched display.
      var applier = FrameApplier()
      var report = FrameReport()
      var frames = applier.read(space.windows, client: client, report: &report)
      let pass = LayoutPass(
        space: space, screen: desktop.screens[0].id, role: .builtIn, layout: .monocle,
        state: SpaceLayoutState(),
        input: LayoutInput(
          bounds: desktop.screens[0].visible, windows: space.windows, frames: frames))
      let placed = session.place(pass, desktop: desktop) { _ in
        applier.apply(
          pass.placed, current: frames, now: 0, client: client, report: &report)
      }
      _ = try placed.get()
      frames = applier.read([second], client: client, report: &report)
      applier.apply(
        [WindowFrame(second, before)], current: frames, now: 0, client: client, report: &report)
      #expect(report.outcomes[second] == .unchanged)
      return result
    }

    print("baseline spaceSwitch read=\(trace.counts.read) write=\(trace.counts.write)")
    #expect(Set(result.concealed) == Set(session.model.space(fixture.one)?.windows ?? []))
    #expect(base.frames[second] == before)
    #expect(trace.counts.read > 0 && trace.counts.write > 0)
    // Every counted write reached the scripted client; none was refused.
    #expect(trace.counts.write == base.moved.count - moved)
    #expect(!base.moved.suffix(trace.counts.write).contains(second))
  }

  @Test func animatedMultiWindowResizeAtFixedTimes() {
    let ids = [10, 20, 30].map { WindowID(pid: $0, number: 1) }
    let start = CGRect(x: 0, y: 0, width: 800, height: 600)
    let base = ScriptedClient(Dictionary(uniqueKeysWithValues: ids.map { ($0, start) }))
    let client = GatedClient(base, gate: OwnerGate(clock: { 0 }))
    let goals = ids.enumerated().map {
      WindowFrame($1, CGRect(x: CGFloat($0) * 300, y: 0, width: 300, height: 600))
    }
    var applier = FrameApplier()
    var report = FrameReport()
    let trace = InteractionTrace(record: { _ in })

    trace.measure(.motion) {
      applier.apply(
        goals, current: base.frames, now: 0, client: client, report: &report, animated: true)
      for now in [0.05, 0.1, 0.2] {
        applier.advance(now: now, client: client, report: &report)
      }
      applier.advance(now: 0.3, client: client, report: &report, finish: true)
    }

    print("baseline motion read=\(trace.counts.read) write=\(trace.counts.write)")
    #expect(!applier.isAnimating)
    #expect(goals.allSatisfy { base.frames[$0.window] == $0.frame })
    #expect(trace.counts.write >= goals.count && trace.counts.write == report.writes)
  }
}
