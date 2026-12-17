import BallastCore
import CoreGraphics
import Testing

extension LayoutFocusTests {
  private struct Desktop {
    var session: SpaceSession
    let desk: TestDesktop<GatedClient<ScriptedClient>>
    let a = WindowID(pid: 10, number: 1)
    let b = WindowID(pid: 40, number: 1)
    let editor = WindowID(pid: 20, number: 3)
    let key: LayoutKey

    init(clock: @escaping () -> Double = { 0 }) throws {
      let fixture = SpaceTransitionTests()
      let (start, original) = try fixture.start()
      session = start
      key = LayoutKey(space: fixture.one, screen: original.screens[0].id)
      desk = TestDesktop(
        GatedClient(original.client, gate: OwnerGate(clock: clock)), screens: original.screens)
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
        space: space, screen: key.screen, layout: layout,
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
