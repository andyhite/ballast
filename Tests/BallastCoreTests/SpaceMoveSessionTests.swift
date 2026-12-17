import BallastCore
import Foundation
import Testing

@Suite struct SpaceMoveSessionTests {
  private let fixture = SpaceTransitionTests()
  private let docked = DisplaySetup(hasBuiltIn: true, externalCount: 1)
  private let panel = DisplayDescriptor(
    id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800))
  private let monitor = DisplayDescriptor(
    id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1000, y: 0, width: 1000, height: 800))

  @Test func restoreResetsAllSpacesAndReconcilesVisibilityWithoutMovingMembership() throws {
    var (session, desktop) = try fixture.start()
    let model = session.model
    let original = session.setup.visible
    let hidden = Set(session.concealer.concealed.keys)
    _ = try session.moveSpace(toDisplayOf: fixture.three, desktop: desktop).get()
    let key = LayoutKey(space: fixture.three, screen: monitor.id)
    let window = try #require(model.space(fixture.three)?.windows.first)
    let frame = try #require(desktop.client.frames[window])
    var state = SpaceLayoutState(layout: .grid, primaryRatio: 0.8)
    state.toggleMaximize(window, frame: frame)
    session.layoutStates[key] = state
    var preferences = LayoutPreferences()
    preferences.stackWidth = 60
    preferences.trackRows = true

    session.resetLayoutOverrides(preferences: preferences)
    _ = try session.showShown(desktop: desktop).get()
    #expect(session.model == model)
    #expect(session.setup.moves.isEmpty)
    #expect(session.setup.visible == original)
    #expect(Set(session.concealer.concealed.keys) == hidden)
    let restored = try #require(session.layoutStates[key])
    #expect(restored.maximized == nil)
    #expect(restored.hasRestoreFrame(window))
    #expect(restored.primaryRatio == 0.6)
    #expect(restored.trackSizing.orientation == .rows)
  }

  @Test(arguments: [false, true])
  func onlyExplicitlySavedMovesSurviveReconnecting(save: Bool) throws {
    var (session, desktop) = try fixture.start()
    let url = desktop.store.url.deletingLastPathComponent().appending(path: "config.json")
    var store = ConfigurationStore(url: url)
    try store.save(fixture.config)
    let before = try Data(contentsOf: url)
    let model = session.model
    _ = try session.moveSpace(toDisplayOf: fixture.three, desktop: desktop).get()
    var resized = monitor
    resized.frame.width = 1500
    session.setup.displaysChanged([resized, panel], model: model, saved: store.active.mappings)
    #expect(session.setup.current?.display(of: fixture.one) == monitor.id)
    #expect(try Data(contentsOf: url) == before)
    if save {
      let move = try #require(session.setup.moves.first)
      var edited = store.active
      try move.apply(to: &edited)
      try store.save(edited)
      session.setup.displaysChanged([panel, monitor], model: model, saved: store.active.mappings)
      #expect(session.setup.moves.isEmpty)
    }
    let saved = try Configuration.parse(Data(contentsOf: url))
    session.setup.displaysChanged([panel], model: model, saved: saved.mappings)
    #expect(session.setup.moves.isEmpty)
    #expect(session.setup.current?.display(of: fixture.one) == panel.id)
    session.setup.displaysChanged([panel, monitor], model: model, saved: saved.mappings)
    #expect(session.setup.current?.display(of: fixture.one) == (save ? monitor.id : panel.id))
    #expect(session.setup.current?.display(of: fixture.two) == panel.id)
    #expect(session.setup.current?.display(of: fixture.three) == monitor.id)
    #expect(session.model == model)
  }

  @Test func aSwapReplaysBothRolesOrNeitherAndKeepsNewerLayouts() throws {
    var (session, desktop) = try fixture.start()
    session.model.focusSpace(fixture.three)
    _ = try session.moveSpace(toDisplayOf: fixture.one, desktop: desktop).get()
    let swap = try #require(session.setup.moves.first { $0.roles[fixture.one] != nil })
    #expect(swap.roles == [fixture.one: .external(1), fixture.three: .builtIn])
    var config = fixture.config
    try config.assign(\.layout, .grid, to: fixture.one, in: docked)
    try config.assign(\.layout, .track, to: fixture.three, in: docked)
    try swap.apply(to: &config)
    let saved = try Configuration.parse(config.encoded()).mapping(for: docked)?.assignments
    #expect(saved?[fixture.one] == SpaceAssignment(role: .external(1), layout: .grid))
    #expect(saved?[fixture.three] == SpaceAssignment(role: .builtIn, layout: .track))
    #expect(saved?[fixture.two] == fixture.config.mapping(for: docked)?.assignments[fixture.two])

    var partial = fixture.config
    var mapping = try #require(partial.mapping(for: docked))
    mapping.assignments[fixture.one] = nil
    partial.setMapping(mapping, for: docked)
    let before = partial
    #expect(throws: Configuration.AssignmentError.noDisplay) { try swap.apply(to: &partial) }
    #expect(partial == before)
    _ = try partial.removeSpace(fixture.one, into: fixture.two)
    let removed = partial
    #expect(throws: Configuration.AssignmentError.spaceRemoved) { try swap.apply(to: &partial) }
    #expect(partial == removed)
  }

  @Test func aFallbackStaysTemporaryEvenAfterMoving() throws {
    var (session, desktop) = try fixture.start()
    var config = fixture.config
    var mapping = try #require(config.mapping(for: docked))
    mapping.assignments[fixture.one] = nil
    config.setMapping(mapping, for: docked)
    session.setup.displaysChanged([panel, monitor], model: session.model, saved: config.mappings)
    _ = try session.moveSpace(toDisplayOf: fixture.three, desktop: desktop).get()
    let move = try #require(session.setup.moves.first)
    #expect(session.setup.current?.resolution.spaces[fixture.one]?.isFallback == true)
    #expect(throws: Configuration.AssignmentError.noDisplay) { try move.apply(to: &config) }
    #expect(config.mapping(for: docked) == mapping)
  }

  @Test func floatsMoveWithTilesAndOverflowReappearsWhenItFits() throws {
    var (session, desktop) = try fixture.start()
    let windows = try #require(session.model.space(fixture.one)?.windows)
    let float = WindowID(pid: 10, number: 9)
    session.model.adopt(float, into: fixture.one, floating: true)
    session.model.focus(windows[0])
    let original = CGRect(x: 120, y: 70, width: 400, height: 210)
    desktop.client.frames[float] = original
    let model = session.model
    let narrow = CGRect(x: 1000, y: 0, width: 600, height: 800)
    desktop.screens[1] = ScreenArea(id: 20, frame: narrow, visible: narrow, primaryHeight: 800)
    let minimums = Dictionary(
      uniqueKeysWithValues: windows.map { ($0, CGSize(width: 350, height: 90)) })
    _ = try session.moveSpace(toDisplayOf: fixture.three, desktop: desktop, minimums: minimums)
      .get()
    #expect(desktop.client.frames[float] == original.offsetBy(dx: 1000, dy: 0))
    let primary = try #require(desktop.client.frames[windows[0]])
    #expect(narrow.contains(primary))
    #expect(session.overflowed == [windows[1]])
    #expect(session.concealer.concealed[windows[1]] != nil)
    #expect(desktop.activated.last == windows[0])
    let moved = session.setup
    desktop.client.writes[windows[1]] = 0
    let refused = session.moveSpace(toDisplayOf: fixture.two, desktop: desktop, minimums: minimums)
    #expect(throws: TransitionRefusal.self) { try refused.get() }
    #expect(session.setup == moved)
    #expect(session.overflowed == [windows[1]])
    desktop.client.writes = [:]
    _ = try session.moveSpace(toDisplayOf: fixture.two, desktop: desktop, minimums: minimums).get()
    #expect(session.overflowed.isEmpty)
    #expect(session.setup.moves.isEmpty)
    #expect(desktop.client.frames[float] == original)
    for id in windows {
      let frame = try #require(desktop.client.frames[id])
      #expect(desktop.screens[0].visible.contains(frame))
      #expect(session.concealer.concealed[id] == nil)
    }
    #expect(session.model == model)
  }

  @Test func floatingOnAnotherDisplayForgetsOnlyTheCommittedTilesSizing() throws {
    var (session, desktop) = try fixture.start()
    let home = LayoutKey(space: fixture.one, screen: panel.id)
    let windows = try #require(session.model.space(fixture.one)?.windows)
    let (a, b) = (windows[0], windows[1])
    session.model.focus(b)
    let input = LayoutInput(bounds: desktop.screens[0].visible, windows: windows)
    var state = SpaceLayoutState(layout: .scrolling)
    state.setTrackSizing(TrackLayout.group(.init(), input, window: b, toward: .previous).sizing)
    state.setScrollSizing(ScrollingLayout.resize(.init(), input, window: a, by: 100))
    state.setScrollSizing(ScrollingLayout.resize(state.scrollSizing, input, window: b, by: 200))
    state.toggleMaximize(b, frame: desktop.client.frames[b])
    session.layoutStates[home] = state
    _ = try session.moveSpace(toDisplayOf: fixture.three, desktop: desktop).get()
    let away = LayoutKey(space: fixture.one, screen: monitor.id)

    func toggle() throws -> TransitionResult {
      let (step, rollback) = session.beginAction(
        .toggleFloat, context: .init(layout: .grid), desktop: desktop)
      try #require(step == .arrange)
      let space = try #require(session.model.space(fixture.one))
      let pass = LayoutPass(
        space: space, screen: away.screen, layout: .grid,
        state: try #require(session.layoutStates[away]),
        input: LayoutInput(
          bounds: desktop.screens[1].visible, windows: windows, floating: space.floating,
          frames: desktop.client.frames))
      return session.place(pass, rollback: rollback, desktop: desktop) { _ in
        var applier = FrameApplier()
        var report = FrameReport()
        applier.apply(
          pass.placed, current: desktop.client.frames, now: 0, client: desktop.client,
          report: &report)
      }
    }

    let before = session.model
    desktop.displaysChange = true
    let refused = try toggle()
    #expect(refused == .failure(.notPrepared))
    #expect(session.model == before)
    #expect(session.layoutStates[home] == state)
    desktop.displaysChange = false
    _ = try toggle().get()
    #expect(session.model.space(fixture.one)?.floating == [b])
    #expect(session.layoutStates[home]?.hasRestoreFrame(b) == true)
    _ = try toggle().get()
    _ = try session.moveSpace(toDisplayOf: fixture.two, desktop: desktop).get()
    let back = try #require(session.layoutStates[home])
    #expect(session.model.space(fixture.one)?.windows == windows)
    #expect(session.model.focusTarget == b)
    #expect(back.trackSizing.groups(windows) == [[a], [b]])
    #expect(back.scrollSizing.widths == [a: 0.6])
  }

  @Test func refusingAVisibleTileRestoresEarlierMovesAndTheVisibilitySwitch() throws {
    var (session, desktop) = try fixture.start()
    let before = session
    let frames = desktop.client.frames
    let windows = try #require(session.model.space(fixture.one)?.windows)
    desktop.client.writes[windows[1]] = 0
    let result = session.moveSpace(toDisplayOf: fixture.three, desktop: desktop)
    #expect(throws: TransitionRefusal.self) { try result.get() }
    #expect(session.setup == before.setup)
    #expect(session.model == before.model)
    #expect(session.placedFrames == before.placedFrames)
    #expect(
      session.concealer.concealed.mapValues(\.restore)
        == before.concealer.concealed.mapValues(\.restore))
    for (id, frame) in frames {
      if before.concealer.concealed[id] == nil {
        #expect(desktop.client.frames[id] == frame)
      } else {
        // A re-parked window can have its new tile size, but must still be off screen.
        let parked = try #require(desktop.client.frames[id])
        #expect(Concealer.exposure(parked, on: desktop.screens) == 0)
      }
    }
    #expect(desktop.activated.isEmpty)
  }
}
