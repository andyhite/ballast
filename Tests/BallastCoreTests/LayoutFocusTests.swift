import BallastCore
import CoreGraphics
import Testing

@Suite struct LayoutFocusTests {
  /// The same two-display desktop as SpaceTransitionTests. Start at the last column so the
  /// previous column is a real overhanging strip and Next wraps to a fully parked window.
  private struct Scene {
    var session: SpaceSession
    let desktop: ScriptedDesktop
    let layout: LayoutName
    let key: LayoutKey
    let windows: [WindowID]
    var front: WindowID { windows.last! }
    var target: WindowID { windows[0] }
    var screen: ScreenArea { desktop.screens[0] }

    init(_ layout: LayoutName) throws {
      let fixture = SpaceTransitionTests()
      var (session, desktop) = try fixture.start()
      let space = fixture.one
      if layout == .scrolling {
        for n in 3...4 {
          let id = WindowID(pid: 10, number: n)
          session.model.adopt(id, into: space)
          desktop.client.frames[id] = CGRect(x: 90, y: 70, width: 600, height: 400)
        }
      }
      windows = try #require(session.model.space(space)?.windows)
      session.model.focus(windows.last!)
      self.session = session
      self.desktop = desktop
      self.layout = layout
      key = LayoutKey(space: space, role: .builtIn)
      _ = try place().get()
    }

    var preview: [WindowFrame] {
      var arrangement = Arrangement(workArea: screen.visible)
      arrangement.tiles = session.placedFrames[key.space] ?? []
      arrangement.raised = session.model.space(key.space)?.lastFocus
      return SpaceSummary.preview(arrangement, focus: arrangement.raised)
    }

    mutating func place(
      _ rollback: ActionRollback? = nil, focus: LayoutFocus = .none, absent: WindowID? = nil,
      adjust: (inout SpaceLayoutState, inout LayoutInput) -> Void = { _, _ in }
    ) -> TransitionResult {
      let space = session.model.space(key.space)!
      var current = desktop.client.frames
      for (id, record) in session.concealer.concealed { current[id] = record.restore }
      if let absent { current[absent] = nil }
      var input = LayoutInput(
        bounds: screen.visible, windows: space.windows.filter { $0 != absent },
        floating: space.floating, frames: current)
      input.preferences.scrollingWidth = 90
      input.displayRight = true
      let pass = LayoutPass(
        space: space, screen: screen.id, role: key.role, layout: layout,
        state: session.layoutStates[key] ?? SpaceLayoutState(), input: input, adjust: adjust)
      let client = desktop.client
      return session.place(pass, rollback: rollback, focus: focus, desktop: desktop) { _ in
        var report = FrameReport()
        var applier = FrameApplier()
        applier.apply(pass.placed, current: client.frames, now: 0, client: client, report: &report)
      }
    }

    mutating func select(_ action: WindowAction, absent: WindowID? = nil) -> TransitionResult {
      let context = ActionContext(
        displays: session.isShown(key.space) ? [key.space: screen.frame] : [:])
      let (step, rollback) = session.beginAction(action, context: context, desktop: desktop)
      #expect(step == .focus(target) || step == .show(key.space))
      return place(rollback, focus: .activate, absent: absent)
    }
  }

  @Test(arguments: [LayoutName.stack, .bsp, .grid, .monocle, .scrolling])
  func nextSkipsAnOmittedMemberButExplicitFocusStillRefusesIt(_ layout: LayoutName) throws {
    var scene = try Scene(layout)
    let absent = WindowID(pid: 10, number: 5)
    scene.session.model.adopt(absent, into: scene.key.space)
    scene.session.model.focus(scene.front)
    _ = try scene.place(absent: absent).get()
    let before = scene.session.model
    let (step, rollback) = scene.session.beginAction(
      .focusWindow(absent), context: .init(), desktop: scene.desktop)
    #expect(step == .focus(absent))
    guard case .failure(.notPrepared) = scene.place(rollback, focus: .activate, absent: absent)
    else {
      Issue.record("Explicit focus should refuse a window without a tile")
      return
    }
    #expect(scene.session.model == before)
    _ = try scene.select(.focusNext, absent: absent).get()
    #expect(scene.desktop.activated == [scene.target])
  }

  @Test(arguments: [LayoutName.monocle, .scrolling])
  func failedSelectionKeepsTheCommittedDesktopUntilRetry(_ layout: LayoutName) throws {
    var scene = try Scene(layout)
    let old = scene.session
    let desktop = scene.desktop
    let frames = desktop.client.frames
    let file = try desktop.store.load()
    let preview = scene.preview
    let target = scene.target
    let front = scene.front
    #expect(old.overflowed.contains(target))
    #expect(!old.isPlainFocus(target) && !old.isPlainFocus(front))
    #expect(preview.last?.window == front)
    if layout == .scrolling {
      let strip = scene.windows[2]
      #expect(!old.overflowed.contains(strip))
      #expect(frames[strip]!.minX < 0)
      #expect(preview.first?.window == strip)
    }

    for fault in ["save", "prepare", "hide", "reveal", "absent"] {
      desktop.failSaves = fault == "save"
      desktop.displaysChange = fault == "prepare"
      desktop.client.writes = [:]
      if fault == "hide" { desktop.client.writes[front] = 0 }
      if fault == "reveal" { desktop.client.writes[target] = 0 }
      let result = scene.select(
        fault == "hide" ? .focusNext : .focusWindow(target),
        absent: fault == "absent" ? target : nil)
      switch result {
      case .failure(.failed(let failure)):
        #expect(failure.window == (fault == "hide" ? front : target))
        #expect(failure.step == (fault == "hide" ? .conceal : .reveal))
        #expect(failure.stranded.isEmpty)
      case .failure(.notPrepared): #expect(["save", "prepare", "absent"].contains(fault))
      default: Issue.record("unexpected result for \(fault): \(result)")
      }
      #expect(scene.session.model == old.model)
      #expect(scene.session.setup == old.setup)
      #expect(scene.session.layoutStates == old.layoutStates)
      #expect(scene.session.placedFrames == old.placedFrames)
      #expect(scene.session.reflows == old.reflows)
      #expect(scene.session.overflowed == old.overflowed)
      #expect(scene.preview == preview)
      #expect(desktop.activated.isEmpty)
      #expect(desktop.client.frames == frames)
      #expect(try desktop.store.load() == file)
    }
    let committed = try scene.select(.focusNext).get()
    #expect(committed.revealed.contains(target))
    #expect(scene.session.model.focusTarget == target)
    #expect(scene.preview.last?.window == target)
    #expect(desktop.activated == [target])
    #expect(scene.session.overflowed.contains(front))
    #expect(!scene.session.overflowed.contains(target))
    if layout == .scrolling {
      #expect(scene.session.layoutStates[scene.key]?.scrollSizing.anchor == target)
    }
    for tile in scene.session.placedFrames[scene.key.space] ?? [] {
      #expect(desktop.client.frames[tile.window] == tile.frame)
    }
    let saved = try desktop.store.load()
    #expect(saved.hidden.contains { $0.window.id == front && $0.restore == frames[front] })
    #expect(!saved.hidden.contains { $0.window.id == target })
    #expect(!desktop.client.moved.contains { $0.pid == 30 })
  }

  @Test func overflowRetriesAnUnverifiedHideBeforeCommittingFocus() throws {
    var scene = try Scene(.monocle)
    let old = scene.session
    let desktop = scene.desktop
    let front = scene.front
    let frame = desktop.client.frames[front]
    desktop.client.ignoresMoves = [front]
    desktop.client.blindAfterMove = [front]
    for _ in 0..<2 {
      guard case .failure(.failed(let failure)) = scene.select(.focusNext) else {
        Issue.record("committed focus without hiding the previous window")
        return
      }
      #expect(failure.window == front && failure.stranded == [front])
      #expect(scene.session.model == old.model && scene.session.overflowed == old.overflowed)
      #expect(scene.session.placedFrames == old.placedFrames)
      #expect(desktop.activated.isEmpty && desktop.client.frames[front] == frame)
      let records = try desktop.store.load().hidden.filter { $0.window.id == front }
      #expect(records.count == 1 && records.first?.restore == frame)
    }
    desktop.client.ignoresMoves = []
    desktop.client.blindAfterMove = []
    desktop.client.frameTimeouts = []
    let saved = try desktop.store.load()
    desktop.client.minimizedRejected = [front]
    #expect(!scene.session.isRevealable(front, desktop: desktop))
    guard case .failure(.failed(let failure)) = scene.select(.focusNext, absent: front) else {
      Issue.record("revealed overflow while the omitted front window was still unverified")
      return
    }
    #expect(failure.window == front && failure.stranded == [front])
    #expect(scene.session.model == old.model && scene.session.overflowed == old.overflowed)
    #expect(scene.session.placedFrames == old.placedFrames && desktop.activated.isEmpty)
    #expect(try desktop.store.load() == saved)
    desktop.client.minimizedRejected = []
    let result = try scene.select(.focusNext).get()
    #expect(result.concealed == [front] && desktop.activated == [scene.target])
    let parked = try #require(desktop.client.frames[front])
    #expect(Concealer.exposure(parked, on: desktop.screens) == 0)
    #expect(scene.session.concealer.concealed[front]?.restore == frame)
    #expect(!desktop.client.moved.contains { $0.pid == 30 })
  }

  @Test func omittedUserMinimizedWindowDoesNotBlockOverflow() throws {
    var scene = try Scene(.monocle)
    let front = scene.front
    let client = scene.desktop.client
    client.ignoresMoves = [front]
    client.blindAfterMove = [front]
    _ = scene.select(.focusNext)
    #expect(scene.session.concealer.uncertain == [front])
    client.frameTimeouts = []
    client.minimized.insert(front)
    let result = try scene.select(.focusNext, absent: front).get()
    #expect(result.revealed == [scene.target])
    #expect(client.minimized.contains(front))
  }

  @Test func refusedOverflowRepairKeepsTheFirstFrameUntilReveal() throws {
    var scene = try Scene(.monocle)
    let old = scene.session
    let desktop = scene.desktop
    let client = desktop.client
    let target = scene.target
    let fixture = SpaceTransitionTests()
    client.blindAfterMove = [target]
    guard case .failure(.failed(let selection)) = scene.select(.focusWindow(target)) else {
      Issue.record("committed an unverified reveal")
      return
    }
    #expect(selection.window == target && selection.step == .reveal)
    #expect(client.frames[target] == scene.screen.visible)
    fixture.expectUncertainA1(scene.session, desktop)

    fixture.heal(desktop)
    client.writes[target] = 0
    for reflow in [true, false] {
      let result = reflow ? scene.place() : scene.session.showShown(desktop: desktop)
      guard case .failure(.failed(let failure)) = result else {
        Issue.record("accepted exposed overflow: \(result)")
        return
      }
      #expect(failure.window == target && failure.stranded == [target])
      #expect(scene.session.model == old.model && scene.session.setup == old.setup)
      #expect(scene.session.overflowed == [target])
      #expect(scene.session.placedFrames == old.placedFrames)
      #expect(desktop.activated.isEmpty && client.frames[target] == scene.screen.visible)
      fixture.expectUncertainA1(scene.session, desktop)
    }

    client.writes[target] = nil
    #expect(try scene.place().get().concealed == [target])
    let parked = try #require(client.frames[target])
    #expect(Concealer.exposure(parked, on: desktop.screens) == 0)
    let records = try desktop.store.load().hidden.filter { $0.window == desktop.key(target) }
    #expect(records.count == 1 && records.first?.parked == parked)
    #expect(!client.moved.contains { $0.pid == 30 })
    try fixture.expectRevealAfterReload(target, desktop)
  }

  @Test func failedActivationDoesNotUndoARepairOfCommittedOverflow() throws {
    var scene = try Scene(.monocle)
    let desktop = scene.desktop
    let target = scene.target
    let old = scene.session
    desktop.client.blindAfterMove = [target]
    _ = scene.select(.focusNext)
    try #require(scene.session.concealer.uncertain == [target])
    SpaceTransitionTests().heal(desktop)
    desktop.refusesFocus = true
    guard case .failure(.failed(let failure)) = scene.place(focus: .activate) else {
      Issue.record("committed a refused activation")
      return
    }
    #expect(failure.step == .focus && failure.stranded.isEmpty)
    #expect(scene.session.model == old.model && scene.session.overflowed == [target])
    let parked = try #require(desktop.client.frames[target])
    #expect(Concealer.exposure(parked, on: desktop.screens) == 0)
    try SpaceTransitionTests().expectRevealAfterReload(target, desktop)
  }

  @Test func clickDuringOverflowRevealAfterCompareKeepsTheNewFocus() throws {
    var scene = try Scene(.monocle)
    let desktop = scene.desktop
    let remote = WindowID(pid: 30, number: 1)
    let target = scene.target
    try scene.session.startComparison(focused: scene.front, desktop: desktop)
    let (step, rollback) = scene.session.beginAction(
      .focusWindow(target), context: ActionContext(), desktop: desktop)
    try #require(step == .focus(target))
    desktop.client.beforeWrite = { [weak desktop] id in
      if id == target { desktop?.comparisonFocus = remote }
    }
    let result = scene.place(rollback, focus: .activate)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("Expected the superseded focus request to roll back")
      return
    }
    #expect(failure.step == .focus && failure.stranded.isEmpty)
    #expect(desktop.comparisonFocus == remote && desktop.activated.isEmpty)
    #expect(scene.session.model.focusTarget == scene.front)
  }

  @Test func failedRollbackKeepsThePhysicalRecoveryRecord() throws {
    var scene = try Scene(.monocle)
    let old = scene.session.model
    let front = scene.front
    let frame = scene.desktop.client.frames[front]
    scene.desktop.client.writes = [front: 1, scene.target: 0]
    guard case .failure(.failed(let failure)) = scene.select(.focusNext) else {
      Issue.record("expected a failed reveal")
      return
    }
    #expect(failure.stranded == [front])
    #expect(scene.session.model == old)
    #expect(scene.session.stranded(desktop: scene.desktop) == [front])
    #expect(scene.desktop.activated.isEmpty)
    let saved = try scene.desktop.store.load()
    #expect(saved.hidden.contains { $0.window.id == front && $0.restore == frame })
  }

  @Test func refusedLayoutKeepsObservedFocusWithoutRequestingActivation() throws {
    var scene = try Scene(.monocle)
    let old = scene.session.model
    let visible = scene.session.setup.visible
    let target = scene.target
    let desk = scene.desktop
    let frames = desk.client.frames
    let overflowed = scene.session.overflowed
    let file = try desk.store.load()
    for fail in [true, false] {
      let rollback = ActionRollback(model: scene.session.model, setup: scene.session.setup)
      #expect(scene.session.focus(target, desktop: desk) == .focused)
      desk.client.writes[target] = fail ? 0 : nil
      let result = scene.place(rollback, focus: .observed)
      if fail {
        #expect(throws: TransitionRefusal.self) { try result.get() }
        // The observed focus stays; visibility, frames, overflow and the saved file do not move.
        #expect(scene.session.model.focusTarget == target && old.focusTarget != target)
        #expect(scene.session.setup.visible == visible)
        #expect(desk.client.frames == frames && scene.session.overflowed == overflowed)
        #expect(try desk.store.load() == file)
        // Targeted actions on a copy now address the observed window.
        var copy = scene.session.model
        let context = ActionContext(displays: [scene.key.space: scene.screen.frame])
        let other = copy.spaceOrder[1]
        #expect(
          WindowActions.plan(.resize(.columns, by: 50), model: &copy, context: context)
            == .resize(target, .columns, by: 50))
        let sendStep = WindowActions.plan(
          .send(to: other, follow: false), model: &copy, context: context)
        #expect(sendStep == .send(target, from: scene.key.space, at: 0, to: other, follow: false))
      } else {
        #expect(try result.get().revealed == [target])
        #expect(scene.preview.last?.window == target)
      }
      #expect(desk.activated.isEmpty)
    }
  }

  @Test func hiddenSpaceSelectionSwitchesDirectlyToItsOverflow() throws {
    var scene = try Scene(.monocle)
    let desk = scene.desktop
    let target = scene.target
    let other = scene.session.model.spaceOrder[1]
    _ = try scene.session.show(other, raise: false, desktop: desk).get()
    let old = scene.session.model
    let visible = scene.session.setup.visible
    desk.client.writes[target] = 0
    #expect(throws: TransitionRefusal.self) { try scene.select(.focusWindow(target)).get() }
    #expect(scene.session.model == old)
    #expect(scene.session.setup.visible == visible)
    #expect(desk.activated.isEmpty)
    #expect(try desk.store.load().shown == other.rawValue)
    desk.client.writes[target] = nil
    #expect(try scene.select(.focusWindow(target)).get().revealed == [target])
    #expect(desk.activated == [target])
    #expect(scene.session.overflowed == [scene.front])
    #expect(scene.preview.map(\.window) == [target])
  }

  @Test func focusLossWhileTheFloatIsAbsentRestoresItsLogicalFrameOnReturn() throws {
    var scene = try Scene(.stack)
    let id = scene.front
    let original = CGRect(x: 137, y: 211, width: 600, height: 400)
    scene.session.model.setFloating(id, true)
    scene.desktop.client.frames[id] = original
    _ = try scene.place { state, input in state.toggleMaximize(id, frame: input.frames[id]) }.get()
    #expect(scene.desktop.client.frames[id] == scene.screen.visible)
    _ = try scene.place(absent: id).get()
    _ = try scene.select(.focusNext, absent: id).get()
    #expect(scene.session.layoutStates[scene.key]?.maximized == nil)
    #expect(scene.desktop.client.frames[id] == scene.screen.visible)
    _ = try scene.place().get()
    #expect(parts(scene.desktop.client.frames[id]) == parts(original))
  }

  @Test(arguments: [false, true], [false, true])
  func maximizeBelongsToOneWindowLifetime(gap: Bool, replacement: Bool) throws {
    var scene = try Scene(.floating)
    let id = scene.front
    let original = CGRect(x: 137, y: 211, width: 600, height: 400)
    let incoming = CGRect(x: 203, y: 91, width: 460, height: 310)
    var tracker = WindowTracker()
    var recovery = Recovery()
    tracker.reconcile(pid: id.pid, listed: scene.windows, alive: nil)
    func reconcile(_ listed: [WindowID]?, replaced: Set<WindowID> = []) {
      let delta = tracker.reconcile(
        pid: id.pid, listed: listed, alive: listed.map { Set($0) }, replaced: replaced)
      guard !delta.isEmpty else { return }
      scene.session.apply(
        delta, decisions: [:], fixed: [], recovery: &recovery, key: scene.desktop.key)
    }

    scene.desktop.client.frames[id] = original
    _ = try scene.place { state, input in state.toggleMaximize(id, frame: input.frames[id]) }.get()
    #expect(scene.desktop.client.frames[id] == scene.screen.visible)
    if gap {
      reconcile([scene.target])
      _ = try scene.select(.focusNext, absent: id).get()
      #expect(scene.session.layoutStates[scene.key]?.maximized == nil)
    }
    // Discovery can see a different element before a later request voids the listing.
    reconcile(nil, replaced: [id])
    #expect(scene.session.layoutStates[scene.key]?.hasRestoreFrame(id) == true)

    let before = scene.session.model
    if replacement { scene.desktop.client.frames[id] = incoming }
    reconcile(scene.windows, replaced: replacement ? [id] : [])
    #expect(scene.session.model == before)
    _ = try scene.place().get()
    if !gap && !replacement {
      #expect(scene.desktop.client.frames[id] == scene.screen.visible)
      _ = try scene.select(.focusNext).get()
    }
    let expected = replacement ? incoming : original
    let placed = scene.session.placedFrames[scene.key.space]
    #expect(placed?.contains(WindowFrame(id, expected)) == true)
    #expect(parts(scene.desktop.client.frames[id]) == parts(expected))
    #expect(scene.session.layoutStates[scene.key]?.hasRestoreFrame(id) == false)
  }

  @Test(arguments: [false, true], [false, true])
  func hiddenMaximizeRevealsOnlyItsOwnLifetime(gap: Bool, replacement: Bool) throws {
    var scene = try Scene(.floating)
    let desk = scene.desktop
    let id = scene.front
    let home = scene.key.space
    let away = scene.session.model.spaceOrder[1]
    let original = CGRect(x: 137, y: 211, width: 600, height: 400)
    let incoming = CGRect(x: 203, y: 91, width: 460, height: 310)
    var tracker = WindowTracker()
    var recovery = Recovery()
    tracker.reconcile(pid: id.pid, listed: scene.windows, alive: nil)
    func reconcile(_ listed: [WindowID]?, replaced: Set<WindowID> = []) throws {
      let delta = tracker.reconcile(
        pid: id.pid, listed: listed, alive: listed.map { Set($0) }, replaced: replaced)
      if scene.session.apply(delta, decisions: [:], fixed: [], recovery: &recovery, key: desk.key) {
        _ = try scene.session.showShown(desktop: desk).get()
      }
    }

    desk.client.frames[id] = original
    _ = try scene.place { state, input in state.toggleMaximize(id, frame: input.frames[id]) }.get()
    _ = try scene.session.show(away, raise: false, desktop: desk).get()
    let before = scene.session.model
    if gap { try reconcile([scene.target]) }
    try reconcile(nil, replaced: [id])
    #expect(scene.session.concealer.concealed[id]?.restore == scene.screen.visible)
    #expect(scene.session.layoutStates[scene.key]?.maximized == id)

    if replacement { desk.client.frames[id] = incoming }
    try reconcile(scene.windows, replaced: replacement ? [id] : [])
    #expect(scene.session.model == before)
    let expected = replacement ? incoming : scene.screen.visible
    let parked = try #require(desk.client.frames[id])
    #expect(Concealer.exposure(parked, on: desk.screens) == 0)
    let saved = try desk.store.load().hidden.first { $0.window.id == id }
    #expect(saved?.restore == expected && saved?.parked == parked)

    _ = try scene.session.show(home, raise: false, desktop: desk).get()
    #expect(desk.client.frames[id] == expected)
    _ = try scene.place().get()
    #expect(scene.session.placedFrames[home]?.contains(WindowFrame(id, expected)) == true)
    _ = try scene.select(.focusNext).get()
    #expect(desk.client.frames[id] == (replacement ? incoming : original))
  }

  @Test func confirmedCloseForgetsMaximizeBeforeNumberReuseWithoutAPass() throws {
    var scene = try Scene(.floating)
    let id = scene.front
    _ = try scene.place { state, input in state.toggleMaximize(id, frame: input.frames[id]) }.get()
    #expect(scene.desktop.client.frames[id] == scene.screen.visible)
    scene.session.remove(id)
    scene.session.model.adopt(id)
    scene.session.model.focus(id)
    let replacement = CGRect(x: 203, y: 91, width: 460, height: 310)
    scene.desktop.client.frames[id] = replacement
    _ = try scene.place().get()
    #expect(scene.session.layoutStates[scene.key]?.maximized == nil)
    #expect(parts(scene.desktop.client.frames[id]) == parts(replacement))
  }
}
