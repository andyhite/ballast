import ApplicationServices
import BallastCore
import Foundation
import Testing

@testable import Ballast

@Suite struct FullscreenRecoveryTests {
  @Test(arguments: [false, true], [AXError.failure, .cannotComplete])
  func failedReadDefersRecovery(afterTakeover: Bool, error: AXError) throws {
    let desk = Desktop()
    let sibling = try #require(desk.focused)
    let id = WindowID(pid: sibling.pid, number: sibling.number + 1)
    let key = try #require(desk.key(id))
    let frame = desk.screens[0].frame
    let home = CGRect(x: 137, y: 211, width: 600, height: 400)
    desk.frames = [id: frame, sibling: home]
    var session = SpaceSession(model: SpaceModel(names: ["One", "Two"]))
    let space = session.model.focusedSpace
    session.model.adopt(sibling, into: space)
    session.model.focus(sibling)
    desk.tracker.reconcile(pid: id.pid, listed: [sibling], alive: nil)
    session.setup.displaysChanged(desk.displays, model: session.model, saved: [:])
    var saved = RecoveryState()
    saved.shown = space.rawValue
    saved.spaces = [.init(id: space.rawValue, windows: [key], floating: [key])]
    saved.hidden = [RecoveryRecord(window: key, restore: home)]
    var recovery = Recovery(saved)
    desk.carried = recovery
    _ = try session.showShown(desktop: desk).get()
    let delta = desk.tracker.reconcile(pid: id.pid, listed: [sibling, id], alive: nil)
    let decision = try #require(recovery.listingDecision(for: key, in: session.model) { .ignore })
    try #require(
      session.apply(
        delta, decisions: [id: decision], fixed: [], recovery: &recovery, key: desk.key))
    let model = session.model
    try #require(model.spaceID(containing: id) == space && session.isShown(space))
    if afterTakeover {
      let taken = recovery.retry(
        live: { $0 == key }, now: 0, concealer: &session.concealer, screens: desk.screens,
        client: desk.client)
      try #require(taken[id] == true)
    }

    var now = 0.0
    let gate = OwnerGate(clock: { now })
    var reads = 0
    var answer = AXError.success
    var fullscreen = true
    desk.allowsPlacement = { window in
      let placement = gate.allowsDesktopPlacement(window, owner: { $0.pid }) { window, value in
        if window == sibling { return .attributeUnsupported }
        reads += 1
        if answer == .success { value = NSNumber(value: fullscreen) }
        return answer
      }
      if window == id && answer != .success {
        let cause: FrameError = answer == .cannotComplete ? .unresponsive : .rejected
        #expect(placement == .failure(cause))
      }
      return placement
    }
    func retry(force: Bool) throws {
      _ = session.retryRecovery(
        &recovery, now: now, force: force, settling: false, desktop: desk)
      desk.carried = recovery
      _ = try session.showShown(desktop: desk).get()
    }
    for tick in 1...3 {
      now = Double(tick)
      if tick > 1 { answer = error }
      try retry(force: tick == 3)
      #expect(desk.moves.isEmpty && desk.frames[id] == frame)
      #expect(desk.saved?.hidden == saved.hidden)
      #expect(session.model == model && desk.focused == sibling && desk.activated.isEmpty)
      let siblingPlacement = desk.desktopPlacement(sibling)
      let timedOut = answer == .cannotComplete
      #expect(siblingPlacement == (timedOut ? .failure(.unresponsive) : .success(true)))
    }
    #expect(reads == (error == .cannotComplete ? 2 : 3))
    answer = .success
    fullscreen = false
    now = 2 + OwnerGate.cooldown
    try retry(force: false)
    #expect(desk.moves == [id] && desk.frames[id] == home)
    #expect(desk.saved?.hidden == [])
    #expect(session.model == model && desk.focused == sibling && desk.activated.isEmpty)
  }

  @Test(arguments: [false, true])
  func rejectedSubroleBlocksAnUnverifiedHideUntilRelisted(send: Bool) throws {
    let desk = Desktop()
    let id = try #require(desk.focused)
    let home = CGRect(x: 137, y: 211, width: 600, height: 400)
    desk.frames[id] = home
    var session = SpaceSession(model: SpaceModel(names: ["One", "Two"]))
    let one = session.model.focusedSpace
    let two = session.model.spaceOrder[1]
    var recovery = Recovery()
    var routes = NativeTabRouting<String>(pid: id.pid)
    var discovery = WindowDiscovery<WindowID>()
    func poll(subrole: String?) {
      let list = discovery.windows(
        listed: [id], direct: nil, ownPID: 1, identify: { $0 },
        candidate: { id, _ in WindowCandidate(id: id, role: "AXWindow", subrole: subrole) },
        confirmed: { _, _ in true })
      let change = routes.reconcile(listed: list.map(\.0), alive: [id]) { _ in nil }
      session.apply(
        change.delta, decisions: [id: .place(space: one, floating: true)], fixed: [],
        recovery: &recovery, key: desk.key)
    }
    var probes = 0
    desk.allowsPlacement = { [gate = desk.gate] window in
      gate.allowsDesktopPlacement(routes.name(of: window)?.target, owner: { $0.pid }) { _, value in
        probes += 1
        value = kCFBooleanFalse
        return .success
      }
    }
    poll(subrole: "AXStandardWindow")
    session.model.focus(id)
    session.setup.displaysChanged([desk.displays[0]], model: session.model, saved: [:])
    let before = session.model
    // Lose frame readback after the first parking request. The window stayed visible.
    desk.onWrite = { [weak desk] in desk?.frames[id] = nil }
    let first = session.show(two, raise: true, desktop: desk)
    guard case .failure(.failed(let failure)) = first else {
      Issue.record("Expected failed parking, got \(first)")
      return
    }
    try #require(failure.stranded == [id] && session.concealer.uncertain == [id])
    let saved = try #require(desk.saved)
    let key = try #require(desk.key(id))
    try #require(saved.hidden == [RecoveryRecord(window: key, restore: home)])
    desk.onWrite = nil
    desk.frames[id] = home
    desk.moves = []
    probes = 0

    func retry() -> TransitionResult {
      if !send { return session.show(two, raise: true, desktop: desk) }
      let (_, rollback) = session.beginAction(
        .send(to: two, follow: false), context: .init(), desktop: desk)
      return session.send(
        id, from: one, to: two, follow: false, rollback: rollback, desktop: desk
      ).sent
    }
    poll(subrole: nil)
    try #require(routes.name(of: id)?.target == nil && routes.recoveryTarget(of: id) == id)
    _ = try session.showShown(desktop: desk).get()
    let result = retry()
    guard case .failure(.failed(let refusal)) = result else {
      Issue.record("Expected refusal without a route, got \(result)")
      return
    }
    #expect(refusal.window == id && refusal.stranded == [id] && refusal.step == .conceal)
    #expect(probes == 0 && desk.moves.isEmpty && desk.activated.isEmpty)
    #expect(session.model == before && session.isShown(one) && desk.saved == saved)
    #expect(session.concealer.uncertain == [id] && desk.frames[id] == home)

    poll(subrole: "AXStandardWindow")
    #expect(try retry().get().concealed == [id])
    #expect(desk.moves == [id] && session.concealer.uncertain.isEmpty)
    #expect(session.isShown(send ? one : two))
    #expect(session.model.spaceID(containing: id) == (send ? two : one))
    #expect(desk.saved?.hidden.count == 1 && desk.saved?.hidden.first?.restore == home)
  }
}
