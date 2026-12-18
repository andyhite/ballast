import Foundation
import Testing

@testable import BallastCore

@Suite struct ObserverCheckpointTests {
  private let fixture = SpaceTransitionTests()
  private let first = WindowID(pid: 10, number: 1)
  private let second = WindowID(pid: 10, number: 2)
  private let hidden = WindowID(pid: 20, number: 1)
  private let sibling = WindowID(pid: 20, number: 2)

  /// The control builds each save and starts each flush cold, with identical write suppression.
  @Test(arguments: [false, true])
  func pollsAndOneChangedSpace(reuse: Bool) throws {
    var (session, desk) = try fixture.start()
    // Undock so both hidden Spaces have real, independent restore-frame projections.
    let display = DisplayDescriptor(
      id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800))
    desk.screens.removeLast()
    session.setup.displaysChanged([display], model: session.model, saved: [:])
    _ = try session.showShown(desktop: desk).get()
    let checkpoint = RecoveryCheckpoint()
    desk.checkpoint = checkpoint
    let updates = ObserverUpdates<[SpaceSummary], Int>()
    var summaries = ObserverSummaries()
    var rows = 0
    var previews = 0
    var deliveries = 0
    var refreshes = 0
    func turn(_ focus: Int) {
      updates.poll {
        updates.activeWindow = focus
        for _ in 0..<3 {
          let saved = checkpoint.save(session, to: desk, publishing: reuse)
          #expect(saved)
          updates.request()
        }
      }
      updates.flush(
        snapshot: {
          if !reuse { summaries = ObserverSummaries() }
          summaries.update(
            session, screens: desk.screens, config: fixture.config, working: WorkingLayouts(),
            minimums: [:], identity: { _ in ("Editor", "", nil, true) }, hidden: { _ in false },
            built: { id, count, preview in
              rows += count
              if preview && !session.isShown(id) { previews += 1 }
            })
          return summaries.spaces
        }, onChange: { _ in deliveries += 1 }, refreshFocus: { refreshes += 1 })
    }
    turn(1)
    let original = summaries.spaces[1].preview
    #expect(Set(original.map(\.window)) == [hidden, sibling])
    #expect(summaries.spaces[2].preview.count == 1)
    let constructions = desk.constructions
    let writes = desk.written.count
    rows = 0
    previews = 0
    for _ in 0..<10 { turn(2) }
    #expect(deliveries == 1 && refreshes == 2)
    #expect(rows == (reuse ? 0 : 50) && previews == (reuse ? 0 : 20))
    #expect(desk.constructions - constructions == (reuse ? 0 : 30))
    #expect(desk.written.count == writes)
    print(
      "10 polls x3 reuse=\(reuse) rows=\(rows) hidden=\(previews) "
        + "recovery=\(desk.constructions - constructions) writes=\(desk.written.count - writes)")

    let before = desk.constructions
    rows = 0
    previews = 0
    session.model.swap(hidden, sibling)
    turn(2)
    #expect(deliveries == 2 && summaries.spaces[1].preview != original)
    #expect(rows == (reuse ? 2 : 5) && previews == (reuse ? 1 : 2))
    #expect(desk.constructions - before == (reuse ? 1 : 3))
    #expect(desk.written.count == writes + 1)
    #expect(try desk.store.load().spaces[1].windows.map(\.id) == [sibling, hidden])
    print(
      "1 changed Space x3 reuse=\(reuse) rows=\(rows) hidden=\(previews) "
        + "recovery=\(desk.constructions - before) writes=\(desk.written.count - writes)")
    updates.request()
    turn(2)
    #expect(deliveries == 3 && refreshes == 4)
  }

  @Test func pendingSaveRollbackFailedWriteAndRetarget() throws {
    var (session, desk) = try fixture.start()
    let checkpoint = RecoveryCheckpoint()
    desk.checkpoint = checkpoint
    func publish() -> Bool { checkpoint.save(session, to: desk, publishing: true) }
    #expect(publish())
    let committed = try desk.store.load()
    let frame = try #require(desk.client.frames[first])
    #expect(session.save(pending: [first: frame], to: desk))
    #expect(try desk.store.load().hidden.contains { $0.window.id == first && $0.restore == frame })
    #expect(publish())
    #expect(try desk.store.load() == committed)
    session.model.setFloating(first, true)
    desk.failSaves = true
    #expect(!publish())
    #expect(try desk.store.load() == committed)
    desk.failSaves = false
    #expect(publish())
    #expect(try desk.store.load().spaces[0].floating.map(\.id) == [first])
    let host = WindowID(pid: hidden.pid, number: 99)
    desk.recoveryHost = { $0 == hidden ? host : $0 }
    #expect(publish())
    let changed = try desk.store.load()
    #expect(changed.hidden.contains { $0.window.id == host })
    #expect(!changed.hidden.contains { $0.window.id == hidden })
    desk.unnameable.insert(hidden)
    #expect(publish())
    #expect(desk.missingKeys.contains(hidden))
    #expect(try desk.store.load() == changed)
    desk.unnameable.remove(hidden)
    session.model.swap(first, second)
    #expect(checkpoint.save(session, to: desk, publishing: false))
    #expect(try desk.store.load().spaces[0].windows.map(\.id) == [second, first])
  }

  @Test func liveNamesTabSelectionAndListingWithoutModelChanges() throws {
    let (session, desk) = try fixture.start()
    let host = WindowID(pid: first.pid, number: 9)
    var routes = NativeTabRouting<String>(pid: first.pid)
    var summaries = ObserverSummaries()
    func select(_ id: WindowID?) {
      _ = routes.reconcile(listed: id.map { [$0] } ?? [], alive: [first, host]) { _ in "bar" }
    }
    func row() -> WindowSummary {
      summaries.update(
        session, screens: desk.screens, config: fixture.config, working: WorkingLayouts(),
        minimums: [:],
        identity: { id in
          ("Editor", routes.title(of: id), routes.name(of: id), routes.name(of: id)?.target != nil)
        }, hidden: { _ in false })
      return summaries.windows[0]
    }
    select(first)
    let name = try #require(row().name)
    routes.updateTitle("Draft", of: first)
    #expect(row().title == "Draft")
    _ = routes.rename(name, to: "Review")
    #expect(row().name?.nickname == "Review")
    select(host)
    #expect(row().name?.target == host)
    select(nil)
    #expect(!row().listed && row().name?.target == nil)
    select(first)
    #expect(row().listed && row().name?.lifetime == name.lifetime)
  }

  @Test func focusGroupsAnchorsAndDisplayGeometryMatchColdProjection() throws {
    var (session, desk) = try fixture.start()
    var summaries = ObserverSummaries()
    var config = fixture.config
    var minimums: [WindowID: CGSize] = [:]
    var working = WorkingLayouts()
    func update(_ value: inout ObserverSummaries) {
      value.update(
        session, screens: desk.screens, config: config, working: working, minimums: minimums,
        identity: { _ in ("Editor", "", nil, true) }, hidden: desk.isAppHidden)
    }
    func check() -> [WindowFrame] {
      var cold = ObserverSummaries()
      update(&cold)
      update(&summaries)
      #expect(summaries.windows == cold.windows)
      #expect(summaries.spaces == cold.spaces)
      return summaries.spaces[1].preview
    }
    let original = check()
    session.model.focus(second)
    #expect(check() == original && summaries.windows[1].active)
    session.anchors[hidden] = WindowAnchor(width: 0.7, height: nil)
    _ = check()
    #expect(summaries.windows[2].anchor?.width == 0.7)
    let anchored = check()
    config.innerGap = 42
    let spaced = check()
    #expect(spaced != anchored)
    let bounds = CGRect(x: 0, y: 0, width: 700, height: 800)
    desk.screens[0] = ScreenArea(id: 1, frame: bounds, visible: bounds, primaryHeight: 800)
    #expect(check() != spaced)
    minimums[hidden] = CGSize(width: 660, height: 100)
    _ = check()
    session.model.group(sibling, with: hidden)
    #expect(check().count == 1 && summaries.windows[2].stack != nil)
    let resolved = try #require(session.setup.current?.resolution.spaces[fixture.two])
    working.set(.floating, for: fixture.two, resolved: resolved)
    #expect(check().count == 2 && summaries.windows[2].stack == nil)
    session.concealer.insert(hidden, Concealment(method: .unverified, restore: bounds))
    _ = check()
    session.setup.show(fixture.two)
    session.overflowed.insert(hidden)
    session.reflows.arranged(fixture.two, [hidden])
    _ = check()
    #expect(summaries.windows[2].overflowed && summaries.windows[2].inLayout)
    desk.hiddenApps.insert(hidden.pid)
    session.reflows.arranged(fixture.two, [])
    _ = check()
    #expect(!summaries.windows[2].overflowed && !summaries.windows[2].inLayout)
    session.model.move(first, to: fixture.two)
    _ = check()
    #expect(summaries.windows.map(\.id) == session.model.spaces.flatMap(\.windows))
  }
}
