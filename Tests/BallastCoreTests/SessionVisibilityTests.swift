import BallastCore
import CoreGraphics
import Foundation
import Testing

// Late session restoration after undocking, through the production restore and visibility
// path: restored order, what is hidden or left alone, and a refused transition retried.

private func w(_ pid: Int32, _ n: Int) -> WindowID { WindowID(pid: pid, number: n) }
private let stay = w(10, 1)
private let r1 = w(20, 1)
private let r2 = w(30, 1)
private let apps = [stay, r1, r2]

private func screen(_ id: UInt32, x: CGFloat) -> ScreenArea {
  let cocoa = CGRect(x: x, y: -800, width: 1000, height: 800)
  return ScreenArea(id: id, frame: cocoa, visible: cocoa, primaryHeight: 0)
}

private let laptop = DisplayDescriptor(
  id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800))
private let monitor = DisplayDescriptor(
  id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1000, y: 0, width: 1000, height: 800))
private let home: [WindowID: CGRect] = Dictionary(
  uniqueKeysWithValues: apps.enumerated().map { i, id in
    (id, CGRect(x: 100, y: 40 + CGFloat(i) * 20, width: 600, height: 400))
  })

private func fingerprint(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }

private enum Exclusion: CaseIterable {
  case hiddenApp
  case fullscreen
  case minimized
}

@Suite struct SessionVisibilityTests {
  let config: Configuration = {
    var config = Configuration(spaces: (1...2).map { .init(id: UInt64($0), name: "Space \($0)") })
    let order = config.spaceOrder
    config.setMapping(
      SetupMapping(
        assignments: [
          order[0]: SpaceAssignment(role: .builtIn, layout: .stack),
          order[1]: SpaceAssignment(role: .external(1), layout: .stack),
        ]), for: DisplaySetup(hasBuiltIn: true, externalCount: 1))
    config.setMapping(
      SetupMapping(
        assignments: Dictionary(
          uniqueKeysWithValues: order.map {
            ($0, SpaceAssignment(role: .builtIn, layout: .stack))
          })), for: DisplaySetup(hasBuiltIn: true, externalCount: 0))
    return config
  }()
  var one: SpaceID { config.spaceOrder[0] }
  var two: SpaceID { config.spaceOrder[1] }

  struct Rig {
    var session: SpaceSession
    let desktop: TestDesktop<ScriptedClient>
    var restoration: SessionRestoration
    let arrivals: [SessionMatcher.Arrival]
  }

  /// Docked with every window adopted on Space one, then undocked: Space two is inactive.
  func rig() throws -> Rig {
    var model = SpaceModel(configuration: config)
    for id in apps { model.adopt(id, into: one) }
    var session = SpaceSession(model: model)
    session.setup.displaysChanged([laptop, monitor], model: model, saved: config.mappings)
    let desktop = TestDesktop(
      ScriptedClient(home), screens: [screen(1, x: 0), screen(20, x: 1000)])
    _ = try session.showShown(desktop: desktop).get()
    desktop.screens = [screen(1, x: 0)]
    session.setup.displaysChanged([laptop], model: model, saved: config.mappings)
    try #require(session.setup.visible == [.builtIn: one])
    let arrivals = try apps.enumerated().map { i, id in
      SessionMatcher.Arrival(
        key: try #require(desktop.key(id)),
        identity: .init(app: fingerprint(UInt8(id.pid)), document: fingerprint(UInt8(i))),
        placement: .ordinary(.place(space: one, floating: false)))
    }
    let hints = [r2, r1].map { id in
      SessionHint(
        id: UUID(), identity: arrivals[apps.firstIndex(of: id)!].identity, space: two,
        floating: false, lastSeen: Date(timeIntervalSince1970: 0))
    }
    return Rig(
      session: session, desktop: desktop, restoration: SessionRestoration(hints: hints),
      arrivals: arrivals)
  }

  private func restore(_ rig: inout Rig) -> TransitionResult? {
    rig.restoration.restore(
      rig.arrivals, completeApps: [fingerprint(10), fingerprint(20), fingerprint(30)],
      now: Date(timeIntervalSince1970: 10), session: &rig.session, desktop: rig.desktop)
  }

  @Test func lateArrivalsMoveToTheInactiveSpaceInHintOrderAndAreHidden() throws {
    var rig = try rig()
    let result = try #require(restore(&rig))
    _ = try result.get()
    #expect(rig.session.model.space(one)?.windows == [stay])
    #expect(rig.session.model.space(two)?.windows == [r2, r1])
    #expect(Set(rig.session.concealer.concealed.keys) == [r1, r2])
    #expect(rig.desktop.client.frames[stay] == home[stay])
    #expect(rig.desktop.activated.isEmpty)
  }

  @Test(arguments: Exclusion.allCases)
  fileprivate func excludedWindowsAreRestoredButNeverConcealed(_ exclusion: Exclusion) throws {
    var rig = try rig()
    switch exclusion {
    case .hiddenApp: rig.desktop.hiddenApps = [r1.pid]
    case .fullscreen: rig.desktop.unconcealable = [r1]
    case .minimized: rig.desktop.client.minimized = [r1]
    }
    let result = try #require(restore(&rig))
    _ = try result.get()
    #expect(rig.session.model.space(two)?.windows == [r2, r1])
    #expect(Set(rig.session.concealer.concealed.keys) == [r2])
    #expect(rig.desktop.client.frames[r1] == home[r1])
    #expect(!rig.desktop.client.moved.contains(r1))
    #expect(rig.desktop.activated.isEmpty)
  }

  @Test func cancellationDuringAClampedHideStopsParkingRetries() throws {
    var rig = try rig()
    let client = rig.desktop.client
    let before = rig.session.model
    for id in [r1, r2] { client.redirectNext[id] = home[id]?.offsetBy(dx: 100, dy: 0) }
    var current = true
    client.onWrite = { _ in current = false }
    _ = rig.restoration.restore(
      rig.arrivals, completeApps: [fingerprint(10), fingerprint(20), fingerprint(30)],
      now: Date(timeIntervalSince1970: 10), session: &rig.session, desktop: rig.desktop,
      isCurrent: { current })
    #expect(client.moved.count == 2)
    #expect(client.frames == home)
    #expect(rig.session.model == before)
    #expect(rig.session.concealer.concealed.isEmpty)
    #expect(rig.desktop.activated.isEmpty)
  }

  @Test(arguments: [false, true])
  func cancellationDuringRevealKeepsTheOriginalHides(legacy: Bool) throws {
    var rig = try rig()
    let client = rig.desktop.client
    for id in [r1, r2] { rig.session.model.move(id, to: two) }
    if legacy {
      client.minimized.insert(r1)
      client.allowUnminimize = true
      let record = RecoveryRecord(
        window: try #require(rig.desktop.key(r1)), restore: try #require(home[r1]), minimized: true)
      _ = try rig.session.concealer.adopt(record, screens: rig.desktop.screens, client: client)
        .get()
      client.frames[r1] = home[r1]?.offsetBy(dx: 100, dy: 0)
    }
    _ = try rig.session.showShown(desktop: rig.desktop).get()
    let before = rig.session.model
    let hints = rig.arrivals.dropFirst().map {
      SessionHint(
        id: UUID(), identity: $0.identity, space: one, floating: false,
        lastSeen: Date(timeIntervalSince1970: 0))
    }
    var restoration = SessionRestoration(hints: hints)
    var current = true
    client.beforeWrite = { _ in current = false }
    _ = restoration.restore(
      rig.arrivals, completeApps: [fingerprint(10), fingerprint(20), fingerprint(30)],
      now: Date(timeIntervalSince1970: 10), session: &rig.session, desktop: rig.desktop,
      isCurrent: { current })
    #expect(!current)
    #expect(rig.session.model == before)
    let saved = try rig.desktop.store.load()
    #expect(Set(saved.hidden.map(\.window.id)) == [r1, r2])
    for id in [r1, r2] {
      let frame = try #require(client.frames[id])
      #expect(!Concealer.isReachable(frame, on: rig.desktop.screens))
      #expect(rig.session.concealer.concealed[id]?.restore == home[id])
    }
    #expect(rig.desktop.activated.isEmpty)
  }

  @Test func refusedVisibilityRestoresTheModelAndRetryKeepsRecoveryFrames() throws {
    var rig = try rig()
    let old = rig.session.model
    rig.desktop.client.writes[r2] = 0
    let refused = try #require(restore(&rig))
    #expect(throws: TransitionRefusal.self) { try refused.get() }
    #expect(rig.session.model == old)
    #expect(rig.session.concealer.concealed.isEmpty)
    #expect(rig.desktop.client.frames == home)
    #expect(rig.desktop.activated.isEmpty)

    rig.desktop.client.writes[r2] = nil
    let retried = try #require(restore(&rig))
    _ = try retried.get()
    #expect(rig.session.model.space(two)?.windows == [r2, r1])
    #expect(Set(rig.session.concealer.concealed.keys) == [r1, r2])
    let saved = try rig.desktop.store.load()
    #expect(Set(saved.hidden.map(\.window.id)) == [r1, r2])
    for hidden in saved.hidden { #expect(hidden.restore == home[hidden.window.id]) }
    #expect(rig.desktop.activated.isEmpty)
  }
}
