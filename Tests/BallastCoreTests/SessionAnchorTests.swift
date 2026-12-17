import CoreGraphics
import Foundation
import Testing

@testable import BallastCore

@Suite struct SessionAnchorTests {
  private let fixture = SpaceTransitionTests()
  private let ids = (1...4).map { WindowID(pid: 10, number: $0) }
  private let now = Date(timeIntervalSince1970: 10)

  private func fingerprint(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }

  private func arrival(_ id: WindowID, _ desktop: ScriptedDesktop, in space: SpaceID)
    -> SessionMatcher.Arrival
  {
    SessionMatcher.Arrival(
      key: desktop.key(id)!,
      identity: .init(app: fingerprint(UInt8(id.pid)), document: fingerprint(UInt8(id.number))),
      placement: .ordinary(.place(space: space, floating: false)))
  }

  private func hint(
    _ arrival: SessionMatcher.Arrival, in space: SpaceID, width: Double? = nil,
    height: Double? = nil, group: SessionHint.Group? = nil
  ) -> SessionHint {
    SessionHint(
      id: UUID(), identity: arrival.identity, space: space, floating: false,
      lastSeen: Date(timeIntervalSince1970: 0), group: group, width: width, height: height)
  }

  /// Windows 1...count on Space one, restored from `make`'s hints.
  private func restored(
    count: Int, _ make: ([SessionMatcher.Arrival]) -> [SessionHint]
  ) throws -> (SpaceSession, ScriptedDesktop, SessionRestoration, [SessionHint]) {
    var (session, desktop) = try fixture.start()
    for id in ids.dropFirst(2).prefix(count - 2) {
      session.model.adopt(id, into: fixture.one)
      desktop.client.frames[id] = desktop.client.frames[ids[0]]
    }
    let arrivals = ids.prefix(count).map { arrival($0, desktop, in: fixture.one) }
    let hints = make(arrivals)
    var restoration = SessionRestoration(hints: hints)
    let result = restoration.restore(
      arrivals, completeApps: [fingerprint(10)], now: now, session: &session, desktop: desktop)
    _ = try #require(result).get()
    return (session, desktop, restoration, hints)
  }

  @Test func repeatedLiveHintKeepsItsFirstPlacementAndPendingNeighborOnce() throws {
    let (_, desktop) = try fixture.start()
    let first = hint(arrival(ids[0], desktop, in: fixture.one), in: fixture.one)
    let missing = hint(arrival(ids[1], desktop, in: fixture.one), in: fixture.one)
    let duplicate = SessionHint(
      id: first.id, identity: first.record.identity, space: fixture.one, floating: true,
      lastSeen: now)
    let merged = SessionHint.merging([first, duplicate], pending: [first, missing], closed: [])
    #expect(merged == [first, missing])
  }

  @Test func repeatedArrivalKeyDoesNotDisruptOtherMatches() throws {
    var (session, desktop) = try fixture.start()
    let first = arrival(ids[0], desktop, in: fixture.one)
    let second = arrival(ids[1], desktop, in: fixture.one)
    let hints = [
      hint(first, in: fixture.one, width: 0.25), hint(second, in: fixture.one, width: 0.5),
    ]
    var restoration = SessionRestoration(hints: hints)
    let result = restoration.restore(
      [first, first, second], completeApps: [fingerprint(10)], now: now,
      session: &session, desktop: desktop)
    _ = try #require(result).get()
    #expect(session.anchors[ids[0]]?.width == 0.25)
    #expect(session.anchors[ids[1]]?.width == 0.5)
  }

  @Test func restoredSharesAndGroupMaximaFeedTheAllocatorAcrossResizeAndRecovery() throws {
    let group = UUID()
    let (session, _, _, _) = try restored(count: 4) { a in
      [
        hint(a[0], in: fixture.one, width: 0.25, group: .init(id: group, rank: 0, selected: false)),
        hint(
          a[1], in: fixture.one, height: 0.5, group: .init(id: group, rank: 1, selected: false)),
        hint(
          a[2], in: fixture.one, width: 0.1, height: 0.3,
          group: .init(id: group, rank: 2, selected: true)),
        hint(a[3], in: fixture.one, width: 0.5),
      ]
    }
    #expect(
      session.anchors == [
        ids[0]: .init(width: 0.25, height: nil), ids[1]: .init(width: nil, height: 0.5),
        ids[2]: .init(width: 0.1, height: 0.3), ids[3]: .init(width: 0.5, height: nil),
      ])
    let space = try #require(session.model.space(fixture.one))
    let stack = try #require(space.stackGroups.first)
    #expect(stack.members == [ids[0], ids[1], ids[2]] && stack.active == ids[2])

    func arrange(_ size: CGSize, minimum: CGFloat? = nil) -> Arrangement {
      var input = LayoutInput(
        bounds: CGRect(origin: .zero, size: size), gap: 0, outerGap: 0, windows: space.windows)
      input.preferences.gridColumns = 2
      input.anchors = session.anchors
      if let minimum { input.minimums = [ids[2]: CGSize(width: minimum, height: 10)] }
      _ = input.project(space.stackGroups)
      return GridLayout.arrange(input)
    }
    let wide = arrange(CGSize(width: 1000, height: 800))
    let outcome = try #require(wide.anchorOutcomes[ids[0]])
    #expect(outcome.width?.requested == 250 && outcome.height?.requested == 400)
    #expect(outcome.height?.constraint == .suspended)
    #expect(wide.anchorOutcomes[ids[3]]?.width?.requested == 500)

    let small = arrange(CGSize(width: 600, height: 400), minimum: 400)
    #expect(small.anchorOutcomes[ids[0]]?.width?.requested == 150)
    #expect(small.tiles.first { $0.window == ids[0] }?.frame.width == 400)
    #expect(small.anchorOutcomes[ids[3]]?.width?.requested == 300)

    let recovered = arrange(CGSize(width: 1000, height: 800))
    #expect(recovered.tiles == wide.tiles)
    #expect(session.anchors[ids[2]] == .init(width: 0.1, height: 0.3))
  }

  @Test func checkpointKeepsPreferredFractionsThroughClampMaximizeAndCompare() throws {
    var (session, desktop, restoration, hints) = try restored(count: 2) { a in
      [
        hint(a[0], in: fixture.one, width: 0.7),
        hint(a[1], in: fixture.one, width: 0.3, height: 0.5),
      ]
    }
    let expected: [UUID: [Double?]] = [hints[0].id: [0.7, nil], hints[1].id: [0.3, 0.5]]
    func stored() -> [UUID: [Double?]] {
      Dictionary(
        uniqueKeysWithValues: restoration.checkpoint(session, nickname: { _ in nil }).map {
          ($0.id, [$0.width, $0.height])
        })
    }
    #expect(session.anchors[ids[0]] == .init(width: 0.7, height: nil))
    #expect(stored() == expected)

    func commit(minimums: [WindowID: CGSize] = [:], maximize: WindowID? = nil) throws {
      let space = try #require(session.model.space(fixture.one))
      let input = LayoutInput(
        screen: desktop.screens[0], screens: desktop.screens, config: .defaults,
        windows: space.windows, floating: [], minimums: minimums,
        frames: desktop.client.frames, anchors: session.anchors)
      var state = SpaceLayoutState()
      if let maximize { state.toggleMaximize(maximize) }
      let pass = LayoutPass(
        space: space, screen: 1, role: .builtIn, layout: .stack, state: state, input: input)
      session.commit(pass)
      for tile in pass.placed { desktop.client.frames[tile.window] = tile.frame }
    }
    try commit(minimums: [ids[0]: CGSize(width: 900, height: 700)])
    #expect(session.anchors[ids[0]] == .init(width: 0.7, height: nil))
    #expect(stored() == expected)
    try commit(maximize: ids[0])
    #expect(stored() == expected)
    try commit()

    _ = try session.startComparison(focused: ids[0], desktop: desktop)
    _ = try session.selectComparison(ids[1], desktop: desktop)
    _ = try session.resizeComparison(by: 40, desktop: desktop)
    #expect(stored() == expected)
    let ended = session.endComparison(.dismiss, desktop: desktop)
    #expect(ended)
    #expect(stored() == expected)
  }
}
