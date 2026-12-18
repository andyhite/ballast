import BallastCore
import CoreGraphics
import Foundation
import Testing

extension LayoutFocusTests {
  private struct Desktop {
    var session: SpaceSession
    let desk: TestDesktop<GatedClient<ScriptedClient>>
    let a = WindowID(pid: 10, number: 1)
    let b = WindowID(pid: 40, number: 1)
    let editor = WindowID(pid: 20, number: 3)
    let key: LayoutKey
    let screen: UInt32

    init(clock: @escaping () -> Double = { 0 }) throws {
      let fixture = SpaceTransitionTests()
      let (start, original) = try fixture.start()
      session = start
      key = LayoutKey(space: fixture.one, role: .builtIn)
      screen = original.screens[0].id
      let gate = OwnerGate(clock: clock, started: { _ in 1 })
      desk = TestDesktop(GatedClient(original.client, gate: gate), screens: original.screens)
      session.remove(WindowID(pid: 10, number: 2))
      add(b)
      session.model.focus(a)
    }

    mutating func add(_ id: WindowID) {
      session.model.adopt(id, into: key.space)
      desk.client.base.frames[id] = CGRect(x: 60, y: 70, width: 500, height: 420)
    }

    mutating func place(_ layout: LayoutName, focus: LayoutFocus = .none) -> TransitionResult {
      let rollback =
        focus == .none ? nil : ActionRollback(model: session.model, setup: session.setup)
      switch focus {
      case .none: break
      case .activate: session.model.focus(b)
      case .observed: #expect(session.focus(b, desktop: desk) == .focused)
      }
      let space = session.model.space(key.space)!
      let client = desk.client
      var applier = FrameApplier()
      var report = FrameReport()
      let visible = space.windows.filter { session.concealer.concealed[$0] == nil }
      var frames = applier.read(visible, client: client, report: &report)
      for id in space.windows {
        if let record = session.concealer.concealed[id], session.isRevealable(id, desktop: desk) {
          frames[id] = record.restore
        }
      }
      report.noteSkipped(in: space, current: frames, client: client)
      var input = LayoutInput(
        bounds: desk.screens[0].visible, windows: space.windows.filter { frames[$0] != nil },
        floating: space.floating, frames: frames)
      input.preferences.scrollingWidth = 45
      let pass = LayoutPass(
        space: space, screen: screen, role: key.role, layout: layout,
        state: session.layoutStates[key] ?? SpaceLayoutState(), input: input, reads: report)
      return session.place(pass, rollback: rollback, focus: focus, desktop: desk) { _ in
        applier.apply(
          pass.placed, current: client.base.frames, now: 0, client: client, report: &report)
      }
    }
  }

  @Test func alreadyParkedBystanderDoesNotBlockMonocleOrWakeItsHiddenSpace() throws {
    var now = 0.0
    var scene = try Desktop(clock: { now })
    let editor = scene.editor
    scene.add(editor)
    scene.session.model.focus(scene.a)
    _ = try scene.place(.monocle).get()
    let client = scene.desk.client.base
    let parked = try #require(scene.session.concealer.concealed[editor])
    client.unreadable = [editor]
    let result = try scene.place(.monocle, focus: .activate).get()
    #expect(result.concealed == [scene.a] && result.revealed == [scene.b])
    #expect(scene.desk.activated == [scene.b])
    client.unreadable = []
    now += OwnerGate.cooldown
    let other = scene.session.model.spaceOrder[1]
    _ = try scene.session.show(other, raise: false, desktop: scene.desk).get()
    let scheduled = scene.session.reflows.recover(
      from: .complete, listed: [editor], shown: scene.session.setup.visible.values, settling: false)
    #expect(!scheduled && scene.session.reflows.pending.isEmpty)
    #expect(scene.session.concealer.concealed[editor] == parked)
  }

  @Test(arguments: [LayoutFocus.activate, .observed])
  func scrollingSkipsOnlyTheHungBystander(focus: LayoutFocus) throws {
    var scene = try Desktop()
    scene.add(scene.editor)
    scene.session.model.focus(scene.a)
    _ = try scene.place(.scrolling).get()
    let client = scene.desk.client.base
    try #require(scene.session.concealer.concealed[scene.editor] == nil)
    let before = client.moved.count
    client.frameTimeouts = [scene.editor]
    _ = try scene.place(.scrolling, focus: focus).get()
    #expect(scene.session.model.focusTarget == scene.b)
    #expect(scene.session.layoutStates[scene.key]?.scrollSizing.anchor == scene.b)
    #expect(scene.session.placedFrames[scene.key.space]?.map(\.window) == [scene.a, scene.b])
    #expect(!client.moved.dropFirst(before).contains(scene.editor))
    #expect(scene.desk.activated == (focus == .activate ? [scene.b] : []))
  }

  @Test func discoveryCooldownRefusesARequiredMonocleHide() throws {
    var scene = try Desktop()
    _ = try scene.place(.monocle).get()
    let before = scene.session.model
    let frames = scene.desk.client.base.frames
    let gate = scene.desk.client.gate
    let pid = scene.a.pid
    let sweep = ObservationSweep(loop: CFRunLoopGetCurrent())
    let listing = gate.discover(
      pid, started: 1, sweep: sweep, trusted: { true },
      {
        gate.askAX(pid, category: .list) { .cannotComplete }
      })
    #expect(listing == nil && gate.cooling == [pid])
    #expect(scene.place(.monocle, focus: .activate) == .failure(.notPrepared))
    #expect(scene.session.model == before && scene.desk.activated.isEmpty)
    #expect(scene.desk.client.base.frames == frames)
  }

  @Test(arguments: [true, false], [LayoutFocus.activate, .observed])
  func unreadableTargetOrRequiredHideRefusesOnlyTheProposedLayout(
    target: Bool, focus: LayoutFocus
  ) throws {
    var scene = try Desktop()
    let layout: LayoutName = target ? .scrolling : .monocle
    _ = try scene.place(layout).get()
    let old = scene.session
    let client = scene.desk.client.base
    let frames = client.frames
    client.frameTimeouts = [target ? scene.b : scene.a]
    let result = scene.place(layout, focus: focus)
    #expect(result == .failure(.notPrepared))
    if focus == .activate {
      #expect(scene.session.model == old.model)
    } else {
      #expect(scene.session.model.focusTarget == scene.b)
    }
    #expect(scene.session.layoutStates == old.layoutStates)
    #expect(scene.session.placedFrames == old.placedFrames)
    #expect(scene.session.overflowed == old.overflowed)
    #expect(scene.session.reflows == old.reflows)
    #expect(client.frames == frames && scene.desk.activated.isEmpty)
  }

  @Test(arguments: [false, true])
  func oneAnswerRetilesOnlyTheShownSpaceWithoutActivation(withSheet: Bool) throws {
    var now = 0.0
    var scene = try Desktop(clock: { now })
    let editor = scene.editor
    let sibling = WindowID(pid: editor.pid, number: 4)
    let editors = withSheet ? [editor] : [editor, sibling]
    for id in editors { scene.add(id) }
    scene.session.model.focus(scene.a)
    let client = scene.desk.client
    let hidden = scene.session.concealer.concealed
    let original = scene.session.model
    client.base.frameTimeouts = [editor]
    _ = try scene.place(.stack).get()
    let space = scene.key.space
    #expect(scene.session.placedFrames[space]?.map(\.window) == [scene.a, scene.b])
    let shown = scene.session.setup.visible.values
    let sheet = WindowID(pid: editor.pid, number: 5)
    let elements = withSheet ? [editor, sheet] : editors
    var discovery = WindowDiscovery<WindowID>()
    var routes = NativeTabRouting<Int>(pid: editor.pid)
    _ = routes.reconcile(listed: editors, alive: nil) { _ in nil }
    func reconcile(failed: Bool = false) -> Bool {
      let windows = client.gate.complete(editor.pid) {
        discovery.windows(
          listed: failed ? nil : elements, direct: editor, ownPID: 1, identify: { $0 },
          candidate: { id, _ in
            if id == sheet { return WindowCandidate(id: id, role: "AXSheet", subrole: nil) }
            return WindowCandidate(id: id, role: "AXWindow", subrole: "AXStandardWindow")
          }, confirmed: { _, _ in true })
      }
      guard let windows else { return false }
      let change = routes.reconcile(
        listed: windows.map(\.0), alive: nil, listing: discovery.listing
      ) { _ in nil }
      #expect(change.delta.isEmpty && change.retargeted.isEmpty)
      if failed {
        #expect(discovery.listing == .failed)
        #expect(routes.listed.contains(editor))
      } else {
        #expect(discovery.listing == (withSheet ? .partial : .complete))
      }
      return scene.session.reflows.recover(
        from: discovery.listing, listed: routes.listed, shown: shown, settling: false)
    }
    #expect(!reconcile())
    now += OwnerGate.cooldown
    #expect(client.frame(of: editor) == .failure(.unresponsive))
    #expect(!reconcile())
    client.base.frameTimeouts = []
    now += OwnerGate.cooldown
    #expect(!reconcile(failed: true))
    #expect(scene.session.reflows.pending.isEmpty)
    #expect(reconcile())
    #expect(!reconcile())
    let requested = scene.session.reflows.take(settling: false)
    try #require(requested == [space])
    let before = client.base.moved.count
    _ = try scene.place(.stack).get()
    let placed = try #require(scene.session.placedFrames[space])
    #expect(placed.map(\.window) == [scene.a, scene.b] + editors)
    for tile in placed { #expect(client.base.frames[tile.window] == tile.frame) }
    #expect(!reconcile() && scene.session.reflows.pending.isEmpty)
    #expect(scene.session.model == original && scene.desk.activated.isEmpty)
    #expect(scene.session.concealer.concealed == hidden)
    for id in hidden.keys { #expect(!client.base.moved.dropFirst(before).contains(id)) }
  }
}

@Suite struct LayoutFocusRecoveryTests {
  enum Stall: CaseIterable { case immediate, firstTickWrite, secondTickWrite }

  @Test(arguments: Stall.allCases, [false, true])
  func stalledWriteRecoversBothTilesOnce(_ stall: Stall, stallsAgain: Bool) throws {
    let animated = stall != .immediate
    let fixture = SpaceTransitionTests()
    var (session, desktop) = try fixture.start()
    let space = try #require(session.model.space(fixture.one))
    let screen = desktop.screens[0]
    let original = session.model
    var now = 0.0
    let client = GatedClient(desktop.client, gate: OwnerGate(clock: { now }))
    var applier = FrameApplier()
    func arrange(retrying: Set<WindowID> = []) throws -> FrameReport {
      var report = FrameReport()
      report.retrying = retrying
      let frames = applier.read(space.windows, client: client, report: &report)
      let input = LayoutInput(bounds: screen.visible, windows: space.windows, frames: frames)
      let key = LayoutKey(space: space.id, role: .builtIn)
      let pass = LayoutPass(
        space: space, screen: screen.id, role: key.role, layout: .stack,
        state: session.layoutStates[key] ?? .init(), input: input, reads: report)
      _ = try session.place(pass, desktop: desktop) { _ in
        _ = applier.apply(
          pass, current: frames, now: now, client: client, report: &report, animated: animated)
      }.get()
      if animated {
        report = FrameReport()
        applier.advance(now: now + 0.04, client: client, report: &report) { id in
          client.isAvailable(id.pid)
        }
      }
      return report
    }

    var writesBeforeStall = stall == .secondTickWrite ? 1 : 0
    desktop.client.onWrite = { _ in
      if writesBeforeStall == 0 {
        now += OwnerGate.slowAnswer + 0.1
      } else {
        writesBeforeStall -= 1
      }
    }
    var report = try arrange()
    #expect(report.writes == (stall == .secondTickWrite ? 2 : 1))
    #expect(!applier.isAnimating)
    for id in space.windows { #expect(report.outcomes[id] == .failed(.unresponsive)) }
    let early = session.scheduleReflow(after: &report)
    #expect(!early && session.reflows.pending.isEmpty)
    func reconcile(_ listing: WindowListing) -> Bool {
      guard client.isAvailable(space.windows[0].pid) else { return false }
      return session.reflows.recover(
        from: listing, listed: space.windows, shown: session.setup.visible.values, settling: false)
    }
    #expect(!reconcile(.complete))
    now += OwnerGate.cooldown
    #expect(!reconcile(.failed))
    #expect(reconcile(.complete))
    #expect(!reconcile(.complete))
    let retrying = session.reflows.retrying
    let requested = session.reflows.take(settling: false)
    try #require(requested == [space.id])
    if !stallsAgain { desktop.client.onWrite = { _ in } }
    var follow = try arrange(retrying: retrying)
    if animated && !stallsAgain {
      applier.advance(now: now + 1, client: client, report: &follow)
    }
    if stallsAgain {
      #expect(follow.count { $0 == .failed(.unresponsive) } > 0)
    } else {
      let placed = try #require(session.placedFrames[space.id])
      #expect(placed.map(\.window) == space.windows)
      for tile in placed { #expect(desktop.client.frames[tile.window] == tile.frame) }
    }
    let repeated = session.scheduleReflow(after: &follow)
    now += OwnerGate.cooldown
    #expect(!repeated && !reconcile(.complete) && session.reflows.pending.isEmpty)
    #expect(session.model == original && desktop.activated.isEmpty)
  }

  @Test(arguments: [false, true])
  func cooldownCannotAlternateRetriesBetweenSiblingsOrOwners(partial: Bool) throws {
    let fixture = SpaceTransitionTests()
    var (session, desktop) = try fixture.start()
    let other = WindowID(pid: 40, number: 1)
    session.model.adopt(other, into: fixture.one)
    let space = try #require(session.model.space(fixture.one))
    let (moving, tiled) = (space.windows[0], space.windows[1])
    let screen = desktop.screens[0]
    var now = 0.0
    let client = GatedClient(desktop.client, gate: OwnerGate(clock: { now }))
    var applier = FrameApplier()
    var report = FrameReport()
    session.reflows.arranged(space.id, space.windows)
    applier.apply(
      [WindowFrame(moving, screen.visible), WindowFrame(tiled, desktop.client.frames[tiled]!)],
      current: desktop.client.frames, now: now, client: client, report: &report, animated: true)
    try #require(report.outcomes[tiled] == .unchanged)
    desktop.client.onWrite = { _ in now += OwnerGate.slowAnswer + 0.1 }
    applier.advance(now: 0.04, client: client, report: &report)
    try #require(report.outcomes[moving] == .failed(.unresponsive))
    let early = session.scheduleReflow(after: &report)
    #expect(!early)

    func recover(_ listed: [WindowID]) -> Bool {
      session.reflows.recover(
        from: .complete, listed: listed, shown: session.setup.visible.values, settling: false)
    }
    now += OwnerGate.cooldown
    try #require(recover([moving, tiled]))
    func retryPass() throws {
      var retry = FrameReport()
      retry.retrying = session.reflows.retrying
      let requested = session.reflows.take(settling: false)
      try #require(requested == [space.id])
      desktop.client.frameTimeouts = [partial ? tiled : moving, other]
      let frames = applier.read(space.windows, client: client, report: &retry)
      retry.noteSkipped(in: space, current: frames, client: client)
      try #require(frames.count == (partial ? 1 : 0))
      if frames.isEmpty {
        session.reflows.arranged(space.id, [], unresponsive: retry.unresponsive(in: space))
      } else {
        let input = LayoutInput(bounds: screen.visible, windows: [moving], frames: frames)
        let pass = LayoutPass(
          space: space, screen: screen.id, role: .builtIn, layout: .stack, state: .init(),
          input: input, reads: retry)
        _ = try session.place(pass, desktop: desktop) { _ in
          _ = applier.apply(
            pass, current: frames, now: now, client: client, report: &retry, animated: true)
        }.get()
        let repeated = session.scheduleReflow(after: &retry)
        #expect(!repeated)
      }
    }
    try retryPass()
    now += OwnerGate.cooldown
    #expect(!recover([moving, tiled]) && session.reflows.pending.isEmpty)
    try #require(recover([other]))
    try retryPass()
    for _ in 0..<6 {
      now += OwnerGate.cooldown
      #expect(!recover([moving, tiled]) && !recover([other]) && session.reflows.pending.isEmpty)
    }

    // A new layout loses the second owner first. Both owners get a fresh attempt.
    session.reflows.arranged(space.id, [moving, tiled], unresponsive: [other])
    try #require(recover([other]))
    try retryPass()
    now += OwnerGate.cooldown
    try #require(recover([moving, tiled]))
    try retryPass()
    #expect(!recover(space.windows) && session.reflows.pending.isEmpty)
  }
}
