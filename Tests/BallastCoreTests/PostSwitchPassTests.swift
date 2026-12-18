import BallastCore
import CoreGraphics
import Testing

/// WindowObserver's tile pass over the planned targets in `spaces` (nil: every shown Space):
/// each is read, placed and applied through `desktop`. Returns the windows it would raise.
@discardableResult
func tileShown<Client: ConcealClient>(
  _ spaces: Set<SpaceID>?, _ session: inout SpaceSession, _ desktop: TestDesktop<Client>
) throws -> [WindowID] {
  var raised: [WindowID] = []
  let plan = try #require(session.plan(screens: desktop.screens))
  for target in plan.targets where spaces?.contains(target.space) ?? true {
    let space = try #require(session.model.space(target.space))
    let role = try #require(session.setup.current?.resolution.spaces[space.id]?.role)
    var applier = FrameApplier()
    var report = FrameReport()
    let frames = applier.read(
      space.windows.filter { session.concealer.concealed[$0] == nil }, client: desktop.client,
      report: &report)
    let members = space.windows.filter { frames[$0] != nil }
    guard !members.isEmpty else { continue }
    let pass = LayoutPass(
      space: space, screen: target.screen.id, role: role, layout: target.layout,
      state: SpaceLayoutState(),
      input: LayoutInput(bounds: target.screen.visible, windows: members, frames: frames),
      reads: report)
    _ = try session.place(pass, desktop: desktop) { _ in
      applier.apply(pass.placed, current: frames, now: 0, client: desktop.client, report: &report)
    }.get()
    if let id = pass.raised { raised.append(id) }
  }
  return raised
}

private func w(_ pid: Int32, _ n: Int) -> WindowID { WindowID(pid: pid, number: n) }
private let (a1, a2, b1, b2, c1) = (w(10, 1), w(10, 2), w(20, 1), w(20, 2), w(30, 1))

/// The pass after a committed switch covers the Spaces the switch affected and no other
/// display. Requests are the scripted clients' modelled operations, not hardware AX traffic.
@Suite struct PostSwitchPassTests {
  let fixture = SpaceTransitionTests()
  var one: SpaceID { fixture.one }
  var two: SpaceID { fixture.two }
  var three: SpaceID { fixture.three }

  /// Spaces one and two share the laptop; three, with c1 alone, has the monitor.
  private func start() throws -> (SpaceSession, ScriptedDesktop, Requests) {
    let (session, desktop) = try fixture.start()
    let requests = Requests()
    desktop.client.onRead = { requests.reads.append($0) }
    desktop.placement = {
      requests.eligibility.append($0)
      return .success(true)
    }
    return (session, desktop, requests)
  }

  private func rollback(_ session: SpaceSession) -> ActionRollback {
    ActionRollback(model: session.model, setup: session.setup)
  }

  @Test func anOrdinarySwitchAsksNothingOfTheOtherDisplay() throws {
    for scoped in [false, true] {
      var (session, original) = try fixture.start()
      let base = original.client
      // c1's owner takes 300 ms to answer anything.
      var ms = 0
      let gate = OwnerGate(clock: { Double(ms) / 1000 })
      gate.logCooldown = { _ in }
      let requests = Requests()
      base.onRead = {
        requests.reads.append($0)
        if $0 == c1 { ms += 300 }
      }
      let desktop = TestDesktop(GatedClient(base, gate: gate), screens: original.screens)
      desktop.placement = {
        requests.eligibility.append($0)
        return .success(true)
      }
      let before = rollback(session)
      let report = try session.show(two, raise: true, rollback: before, desktop: desktop).get()
      #expect(report.concealed == [a1, a2] && report.revealed == [b1, b2])
      let affected = session.shownSpaces(
        affectedBy: report, selecting: [two], since: before.visible)
      #expect(affected == [two])

      let (reads, checks, moves, waited) = (
        requests.reads.count, requests.eligibility.count, base.moved.count, ms
      )
      let raised = try tileShown(scoped ? affected : nil, &session, desktop)
      let other = (
        reads: requests.reads.dropFirst(reads).filter { $0 == c1 }.count,
        checks: requests.eligibility.dropFirst(checks).filter { $0 == c1 }.count,
        writes: base.moved.dropFirst(moves).filter { $0 == c1 }.count
      )
      print(
        "postSwitch \(scoped ? "after" : "before") total reads="
          + "\(requests.reads.count - reads) otherDisplay reads=\(other.reads) "
          + "eligibility=\(other.checks) writes=\(other.writes) raised=\(raised.count) "
          + "scriptedOwnerMS=\(ms - waited)")
      if scoped {
        #expect(other.reads == 0 && other.checks == 0 && other.writes == 0)
        #expect(!raised.contains(c1) && ms == waited && gate.cooling.isEmpty)
      } else {
        #expect(other.reads > 0 && ms > waited)
      }
      // The retiled Space is arranged on the laptop and focus stays where the switch put it.
      let tiles = try #require(session.placedFrames[two])
      #expect(tiles.map(\.window) == [b1, b2])
      #expect(tiles.allSatisfy { original.screens[0].visible.contains($0.frame) })
      #expect(desktop.activated == [b1] && session.model.focusTarget == b1)
      #expect(Set(session.concealer.concealed.keys) == [a1, a2])
      #expect(session.setup.visible == [.builtIn: two, .external(1): three])
    }
  }

  @Test func onlyTheRetiledSpacesFrontWindowIsRaised() throws {
    var fixture = SpaceTransitionTests()
    let roles: [(SpaceID, ScreenRole)] = [(one, .builtIn), (two, .builtIn), (three, .external(1))]
    fixture.config.setMapping(
      SetupMapping(
        assignments: Dictionary(
          uniqueKeysWithValues: roles.map { ($0, SpaceAssignment(role: $1, layout: .monocle)) })),
      for: DisplaySetup(hasBuiltIn: true, externalCount: 1))
    var (session, desktop) = try fixture.start()
    let before = rollback(session)
    let report = try session.show(two, raise: true, rollback: before, desktop: desktop).get()
    let affected = session.shownSpaces(affectedBy: report, selecting: [two], since: before.visible)
    #expect(affected == [two])
    #expect(try tileShown(affected, &session, desktop) == [b1])
    // The unfiltered pass would have raised the monitor's window as well.
    #expect(try tileShown(nil, &session, desktop) == [b1, c1])
    #expect(desktop.activated == [b1] && session.model.focusTarget == b1)
  }

  @Test func sendAndFollowRetilesAVisibleSourceWithItsTarget() throws {
    var (session, desktop, _) = try start()
    let (step, before) = fixture.begin(.send(to: three, follow: true), &session)
    #expect(step == .send(a1, from: one, at: 0, to: three, follow: true))
    let (sent, followed) = session.send(
      a1, from: one, to: three, follow: true, rollback: before, desktop: desktop)
    let report = try #require(try followed?.get())
    #expect(try sent.get() == report)
    // The laptop still shows the source, short one window.
    let affected = session.shownSpaces(
      affectedBy: report, selecting: [three, one], since: before.visible)
    #expect(affected == [one, three])
    try tileShown(affected, &session, desktop)
    #expect(session.placedFrames[one]?.map(\.window) == [a2])
    #expect(session.placedFrames[three].map { Set($0.map(\.window)) } == [c1, a1])
    #expect(session.model.focusedSpace == three && session.model.focusTarget == a1)
    #expect(desktop.activated == [a1])
    #expect(Set(session.concealer.concealed.keys) == [b1, b2])
  }

  @Test func sendAndFollowToAHiddenSpaceRetilesOnlyWhatIsShown() throws {
    var (session, desktop, requests) = try start()
    let (_, before) = fixture.begin(.send(to: two, follow: true), &session)
    let (_, followed) = session.send(
      a1, from: one, to: two, follow: true, rollback: before, desktop: desktop)
    let report = try #require(try followed?.get())
    let affected = session.shownSpaces(
      affectedBy: report, selecting: [two, one], since: before.visible)
    #expect(affected == [two])
    requests.clear()
    try tileShown(affected, &session, desktop)
    #expect(!requests.asked(c1))
    #expect(session.placedFrames[two].map { Set($0.map(\.window)) } == [a1, b1, b2])
  }

  @Test func observedFocusRetilesTheSpaceItShowedWithoutActivating() throws {
    var (session, desktop, requests) = try start()
    let before = rollback(session)
    guard case .switched(.success(let report)) = session.focus(b1, desktop: desktop) else {
      Issue.record("not switched")
      return
    }
    let affected = session.shownSpaces(affectedBy: report, selecting: [two], since: before.visible)
    #expect(affected == [two])
    requests.clear()
    let raised = try tileShown(affected, &session, desktop)
    #expect(!requests.asked(c1) && !raised.contains(c1))
    #expect(desktop.activated.isEmpty && session.model.focusTarget == b1)
    #expect(session.placedFrames[two]?.map(\.window) == [b1, b2])
  }

  @Test func anAlreadyVisibleTargetRetilesOnlyItself() throws {
    var (session, desktop, requests) = try start()
    let moves = desktop.client.moved
    let before = rollback(session)
    let report = try session.show(three, raise: true, rollback: before, desktop: desktop).get()
    #expect(report.concealed.isEmpty && report.revealed.isEmpty)
    let affected = session.shownSpaces(
      affectedBy: report, selecting: [three], since: before.visible)
    #expect(affected == [three])
    requests.clear()
    try tileShown(affected, &session, desktop)
    #expect(!requests.asked(a1) && !requests.asked(a2))
    #expect(!desktop.client.moved.dropFirst(moves.count).contains { $0.pid == a1.pid })
    #expect(desktop.activated == [c1] && session.model.focusedSpace == three)
    #expect(session.setup.visible == before.visible)
  }

  @Test func attachedWindowsFollowTheSwitchWithoutWideningThePass() throws {
    var (session, desktop, requests) = try start()
    // A dialog of each Space: attached windows follow visibility but are never laid out.
    let (sheet1, sheet2, sheet3) = (w(10, 9), w(20, 9), w(30, 9))
    let spot = CGRect(x: 200, y: 100, width: 300, height: 200)
    for (id, space, x) in [(sheet1, one, 0.0), (sheet2, two, 0.0), (sheet3, three, 1000.0)] {
      desktop.client.frames[id] = spot.offsetBy(dx: x, dy: 0)
      let attached = session.model.adoptAttached(id, into: space)
      #expect(attached)
    }
    _ = try session.showShown(desktop: desktop).get()
    #expect(session.concealer.concealed[sheet2] != nil)

    let before = rollback(session)
    let report = try session.show(two, raise: true, rollback: before, desktop: desktop).get()
    #expect(
      session.concealer.concealed[sheet1] != nil && session.concealer.concealed[sheet2] == nil)
    #expect(desktop.client.frames[sheet2] == spot)
    let affected = session.shownSpaces(affectedBy: report, selecting: [two], since: before.visible)
    #expect(affected == [two])
    requests.clear()
    try tileShown(affected, &session, desktop)
    #expect(!requests.asked(c1) && !requests.asked(sheet3))
    #expect(session.placedFrames[two]?.map(\.window) == [b1, b2])
    #expect(desktop.client.frames[sheet2] == spot && desktop.client.frames[sheet3] != nil)
  }

  @Test func anEmptySpaceHasNothingToArrangeOrRaise() throws {
    var (session, desktop, requests) = try start()
    for id in [b1, b2] {
      session.model.remove(id)
      session.concealer.forget(id)
      desktop.client.frames[id] = nil
    }
    let before = rollback(session)
    let report = try session.show(two, raise: true, rollback: before, desktop: desktop).get()
    let affected = session.shownSpaces(affectedBy: report, selecting: [two], since: before.visible)
    #expect(affected == [two])
    let moves = desktop.client.moved.count
    requests.clear()
    let raised = try tileShown(affected, &session, desktop)
    #expect(raised.isEmpty && requests.reads.isEmpty && desktop.client.moved.count == moves)
    #expect(session.placedFrames[two] == nil && desktop.released == [[a1, a2]])
  }

  @Test func aSwitchThatShowsAnotherDisplaysWindowRetilesThatDisplayToo() throws {
    var (session, desktop, _) = try start()
    // b2 joined the monitor's Space while hidden; this switch is what brings it back.
    session.model.move(b2, to: three)
    let before = rollback(session)
    let report = try session.show(two, raise: true, rollback: before, desktop: desktop).get()
    #expect(Set(report.revealed) == [b1, b2])
    let affected = session.shownSpaces(affectedBy: report, selecting: [two], since: before.visible)
    #expect(affected == [two, three])
    try tileShown(affected, &session, desktop)
    #expect(session.placedFrames[three].map { Set($0.map(\.window)) } == [c1, b2])
    #expect(session.placedFrames[two]?.map(\.window) == [b1])
  }

  @Test func aFailedSwitchLeavesEveryDisplayAsItWas() throws {
    var (session, desktop, requests) = try start()
    let original = session.model
    let shown = session.setup.visible
    desktop.client.writes[b1] = 0
    let before = rollback(session)
    let result = session.show(two, raise: true, rollback: before, desktop: desktop)
    // No report, so no pass follows: the observer only reports the refusal.
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(failure.window == b1 && failure.stranded.isEmpty)
    #expect(session.model == original && session.setup.visible == shown)
    #expect(Set(session.concealer.concealed.keys) == [b1, b2])
    #expect(desktop.activated.isEmpty && !desktop.client.moved.contains(c1))
    #expect(!requests.reads.contains(c1))
  }
}

private final class Requests {
  /// Frame and minimize reads, in order.
  var reads: [WindowID] = []
  /// Desktop placement checks, in order.
  var eligibility: [WindowID] = []

  func clear() {
    reads = []
    eligibility = []
  }

  func asked(_ window: WindowID) -> Bool { reads.contains(window) || eligibility.contains(window) }
}
