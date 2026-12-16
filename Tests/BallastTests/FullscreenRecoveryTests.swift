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
      let placement = gate.allowsDesktopPlacement(window.pid) { value in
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
}
