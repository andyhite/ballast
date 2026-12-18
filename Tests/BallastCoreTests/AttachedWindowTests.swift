import BallastCore
import CoreGraphics
import Foundation
import Testing

private func w(_ n: Int) -> WindowID { WindowID(pid: 1, number: n) }
private func key(_ n: Int) -> WindowKey { WindowKey(pid: 1, started: 1000, number: n) }

@Suite struct AttachedWindowModelTests {
  private func model() -> (SpaceModel, SpaceID, SpaceID) {
    var model = SpaceModel(names: ["One", "Two", "Three"])
    let ids = model.spaceOrder
    model.adopt(w(1), into: ids[0])
    model.adopt(w(2), into: ids[0])
    let attached = model.adoptAttached(w(9), into: ids[0])
    #expect(attached)
    return (model, ids[0], ids[1])
  }

  @Test func attachedWindowsHaveASpaceButNoMembership() {
    let (model, one, _) = model()
    let space = model.space(one)!
    #expect(space.attached == [w(9)])
    #expect(space.windows == [w(1), w(2)] && space.recency == [w(1), w(2)])
    #expect(space.floating.isEmpty && space.stackGroups.isEmpty)
    #expect(model.spaceID(containing: w(9)) == one && model.isAttached(w(9)))
    #expect(model.memberSpaceID(containing: w(9)) == nil)
    #expect(model.memberSpaceID(containing: w(1)) == one && !model.isAttached(w(1)))
  }

  @Test func attachedWindowsRefuseEveryMemberOperation() {
    var (model, one, _) = model()
    let before = model
    let results = [
      model.adoptAttached(w(9)), model.adopt(w(9)), model.setFloating(w(9), true),
      model.swap(w(1), w(9)), model.swap(w(9), w(1)), model.group(w(9), with: w(1)),
      model.group(w(1), with: w(9)), model.reorder(w(9), to: 0), model.reorder(w(9), after: w(1)),
      model.detachFromGroup(w(9)), model.ungroup(containing: w(9)),
    ]
    #expect(!results.contains(true))
    #expect(model == before && model.space(one)?.lastFocus == w(1))
  }

  @Test func focusingAnAttachedWindowOnlyMovesTheFocusedSpace() {
    var (model, _, two) = model()
    model.focusSpace(two)
    let focused = model.focus(w(9))
    #expect(focused)
    #expect(model.focusedSpace == model.spaceOrder[0])
    #expect(model.space(model.focusedSpace)?.recency == [w(1), w(2)])
    #expect(model.previousWindow == nil)
  }

  @Test func attachedWindowsMoveWithTheirSpaceAndGoWhenClosed() {
    var (model, one, two) = model()
    let moved = model.move(w(9), to: two)
    #expect(moved)
    #expect(model.space(one)?.attached.isEmpty == true && model.space(two)?.attached == [w(9)])
    #expect(model.isAttached(w(9)) && model.spaceID(containing: w(9)) == two)
    #expect(model.space(two)?.windows.isEmpty == true)
    let again = model.move(w(9), to: two)
    let merged = model.removeSpace(two, into: one)
    #expect(!again && merged)
    #expect(model.space(one)?.attached == [w(9)] && model.spaceID(containing: w(9)) == one)
    let removed = model.remove(w(9))
    #expect(removed)
    #expect(model.spaceID(containing: w(9)) == nil && model.space(one)?.attached.isEmpty == true)
  }

  @Test func theModelAdoptsAnAttachDecisionAsAttached() {
    var model = SpaceModel(names: ["One", "Two"])
    let adopted = model.adopt(w(5), as: .attach)
    #expect(adopted)
    #expect(model.isAttached(w(5)) && model.space(model.focusedSpace)?.windows.isEmpty == true)
  }
}

@Suite struct AttachedWindowPlacementTests {
  @Test func spaceVisibilityConcealsAndRevealsAttachedWindows() throws {
    var model = SpaceModel(names: ["One", "Two"])
    let ids = model.spaceOrder
    model.adopt(w(1), into: ids[0])
    model.adoptAttached(w(8), into: ids[0])
    model.adoptAttached(w(9), into: ids[1])
    let display = DisplayDescriptor(
      id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800))
    var tracker = SetupTracker()
    tracker.displaysChanged([display], model: model, saved: Configuration.defaults.mappings)
    tracker.show(ids[0])
    let cocoa = CGRect(x: 0, y: -800, width: 1000, height: 800)
    let screens = [ScreenArea(id: 1, frame: cocoa, visible: cocoa, primaryHeight: 0)]
    func plan(concealed: Set<WindowID>) throws -> PlacementPlan {
      try #require(
        PlacementPlan(
          model: model, arrangement: tracker.current!, visible: tracker.visible, screens: screens,
          concealed: concealed))
    }
    let first = try plan(concealed: [])
    #expect(first.conceal == [w(9)] && first.reveal.isEmpty)
    // The attached window of the shown Space returns with it; it never gets a tile.
    let back = try plan(concealed: [w(8)])
    #expect(back.reveal == [w(8)])
  }
}

@Suite struct AttachedWindowRecoveryTests {
  @Test func attachedWindowsRoundTripAndOldFilesStillDecode() throws {
    var state = RecoveryState()
    state.spaces = [.init(id: 0, windows: [key(1)], attached: [key(9)])]
    let decoded = try JSONDecoder().decode(RecoveryState.self, from: JSONEncoder().encode(state))
    #expect(decoded.spaces[0].attached == [key(9)] && decoded == state)

    var legacy = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
    var spaces = try #require(legacy["spaces"] as? [[String: Any]])
    spaces[0]["attached"] = nil
    legacy["spaces"] = spaces
    let old = try JSONDecoder().decode(
      RecoveryState.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(old.spaces[0].attached.isEmpty && old.spaces[0].windows == [key(1)])
  }

  @Test func savingKeepsLiveAndUnmatchedAttachedWindows() {
    var model = SpaceModel(names: ["One", "Two"])
    let ids = model.spaceOrder
    model.adoptAttached(w(9), into: ids[1])
    var saved = RecoveryState()
    saved.spaces = [.init(id: ids[1].rawValue, windows: [], attached: [key(7)])]
    let state = RecoveryState(
      model: model, shown: ids[0], concealer: Concealer(), carried: Recovery(saved)
    ) { id in key(id.number) }
    #expect(state.spaces[1].attached == [key(9), key(7)] && state.spaces[1].windows.isEmpty)
  }

  @Test func formerlyAttachedPanelFloatsOnItsSavedSpace() {
    var model = SpaceModel(names: ["One", "Two"])
    let two = model.spaceOrder[1]
    var saved = RecoveryState()
    saved.spaces = [.init(id: two.rawValue, windows: [], attached: [key(9)])]
    var recovery = Recovery(saved)
    let placed = recovery.adopt(
      w(9), key: key(9), as: .place(space: model.focusedSpace, floating: true), in: &model)
    #expect(placed && model.memberSpaceID(containing: w(9)) == two)
    #expect(model.space(two)?.floating.contains(w(9)) == true)
    #expect(recovery.leftover.spaces[0].attached.isEmpty)
  }

  @Test func aReturningAttachedWindowGoesBackToItsSavedSpaceAsAttached() {
    var model = SpaceModel(names: ["One", "Two"])
    let ids = model.spaceOrder
    var saved = RecoveryState()
    saved.spaces = [.init(id: ids[1].rawValue, windows: [], attached: [key(9)])]
    var recovery = Recovery(saved)
    let restored = recovery.adopt(w(9), key: key(9), as: .attach, in: &model)
    #expect(restored)
    #expect(model.spaceID(containing: w(9)) == ids[1] && model.isAttached(w(9)))
    #expect(model.spaces.allSatisfy { $0.windows.isEmpty })
    #expect(recovery.leftover.spaces[0].attached.isEmpty)
    // An unknown one joins the focused Space, still attached.
    let fresh = recovery.adopt(w(10), key: key(10), as: .attach, in: &model)
    #expect(!fresh)
    #expect(model.spaceID(containing: w(10)) == model.focusedSpace && model.isAttached(w(10)))
  }
}

private func screen(_ id: UInt32, x: CGFloat) -> ScreenArea {
  let cocoa = CGRect(x: x, y: -800, width: 1000, height: 800)
  return ScreenArea(id: id, frame: cocoa, visible: cocoa, primaryHeight: 0)
}

@Suite struct AttachedWindowSwitchTests {
  private static let displays = [
    DisplayDescriptor(
      id: 1, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1000, height: 800)),
    DisplayDescriptor(
      id: 20, isBuiltIn: false, frame: DisplayFrame(x: 1000, y: 0, width: 1000, height: 800)),
  ]
  private let a1 = w(1)
  private let b1 = w(2)
  private let onOne = WindowID(pid: 2, number: 8)
  private let onTwo = w(9)
  var config: Configuration = {
    var config = Configuration(spaces: (1...3).map { .init(id: UInt64($0), name: "Space \($0)") })
    let s = config.spaceOrder
    let roles: [ScreenRole] = [.builtIn, .builtIn, .external(1)]
    config.setMapping(
      SetupMapping(
        assignments: Dictionary(
          uniqueKeysWithValues: s.indices.map {
            (s[$0], SpaceAssignment(role: roles[$0], layout: .stack))
          })), for: DisplaySetup(hasBuiltIn: true, externalCount: 1))
    return config
  }()

  private func start(refusing: Set<WindowID> = []) throws -> (SpaceSession, ScriptedDesktop) {
    var model = SpaceModel(configuration: config)
    let s = config.spaceOrder
    model.adopt(a1, into: s[0])
    model.adopt(b1, into: s[1])
    model.adoptAttached(onOne, into: s[0])
    model.adoptAttached(onTwo, into: s[1])
    var session = SpaceSession(model: model)
    session.setup.displaysChanged(Self.displays, model: model, saved: config.mappings)
    let frames = Dictionary(
      uniqueKeysWithValues: [a1, b1, onOne, onTwo].enumerated().map {
        ($1, CGRect(x: 100, y: 40 + CGFloat($0) * 20, width: 300, height: 200))
      })
    let client = ScriptedClient(frames)
    client.ignoresMoves = refusing
    let desktop = ScriptedDesktop(
      client, screens: [screen(1, x: 0), screen(20, x: 1000)])
    return (session, desktop)
  }

  @Test func showingASpaceSwapsTheAttachedWindowsOfTheSpacesItReplaces() throws {
    var (session, desktop) = try start()
    _ = try session.showShown(desktop: desktop).get()
    #expect(Set(session.concealer.concealed.keys) == [b1, onTwo])
    _ = try session.show(config.spaceOrder[1], raise: false, desktop: desktop).get()
    #expect(Set(session.concealer.concealed.keys) == [a1, onOne])
    #expect(desktop.client.frames[onTwo] == CGRect(x: 100, y: 100, width: 300, height: 200))
    let saved = try desktop.store.load().hidden.map(\.window.id).sorted { $0.number < $1.number }
    #expect(saved == [a1, onOne])
  }

  @Test(arguments: [false, true])
  func emptySwitchReleasesAParkedDialog(withOtherOwner: Bool) throws {
    var (session, desktop) = try start()
    if !withOtherOwner { session.model.remove(a1) }
    session.model.remove(b1)
    session.model.remove(onTwo)
    let focused = session.model.focus(onOne)
    #expect(focused)
    _ = try session.show(config.spaceOrder[1], raise: true, desktop: desktop).get()

    let frame = try #require(desktop.client.frames[onOne])
    #expect(Concealer.exposure(frame, on: desktop.screens) == 0)
    let expected: Set<WindowID> = withOtherOwner ? [a1, onOne] : [onOne]
    #expect(desktop.released.map { Set($0) } == [expected])
    #expect(desktop.activated.isEmpty)
  }

  @Test func visibleTargetTakesFocusInsteadOfReleasingTheDialog() throws {
    var (session, desktop) = try start()
    session.model.focus(onOne)
    _ = try session.show(config.spaceOrder[1], raise: true, desktop: desktop).get()
    #expect(session.concealer.concealed[onOne] != nil)
    #expect(desktop.activated == [b1] && desktop.released.isEmpty)
  }

  @Test func refusedDialogReleaseRestoresItsFrameAndSpace() throws {
    var (session, desktop) = try start()
    session.model.remove(a1)
    session.model.remove(b1)
    session.model.remove(onTwo)
    let home = try #require(desktop.client.frames[onOne])
    desktop.refusesFocus = true
    let result = session.show(config.spaceOrder[1], raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("Expected refused dialog release, got \(result)")
      return
    }
    #expect(failure.step == .focus && failure.window == onOne && failure.stranded.isEmpty)
    #expect(session.isShown(config.spaceOrder[0]) && desktop.client.frames[onOne] == home)
    #expect(session.concealer.concealed[onOne] == nil)
    #expect(try desktop.store.load().hidden.isEmpty)
  }

  @Test func refusedReleaseDoesNotExposeADialogFromAnAlreadyHiddenSpace() throws {
    var (session, desktop) = try start()
    session.model.remove(a1)
    session.model.remove(b1)
    desktop.refusesFocus = true
    let result = session.show(config.spaceOrder[0], raise: true, desktop: desktop)
    guard case .failure(.failed(let failure)) = result else {
      Issue.record("Expected refused dialog release, got \(result)")
      return
    }
    #expect(failure.step == .focus && failure.window == onTwo)
    let frame = try #require(desktop.client.frames[onTwo])
    #expect(Concealer.exposure(frame, on: desktop.screens) == 0)
    #expect(try desktop.store.load().hidden.map(\.window.id) == [onTwo])
  }

  @Test(arguments: [false, true])
  func unparkedDialogKeepsFocus(minimized: Bool) throws {
    var (session, desktop) = try start(refusing: minimized ? [] : [onOne])
    if minimized { desktop.client.minimized = [onOne] }
    session.model.remove(a1)
    session.model.remove(b1)
    session.model.remove(onTwo)
    _ = try session.show(config.spaceOrder[1], raise: true, desktop: desktop).get()
    #expect(session.isShown(config.spaceOrder[1]))
    #expect(session.concealer.concealed[onOne] == nil && desktop.released.isEmpty)
  }

  @Test func anAttachedWindowThatWillNotParkNeverCancelsTheSwitch() throws {
    var (session, desktop) = try start(refusing: [onTwo])
    let report = try session.showShown(desktop: desktop).get()
    #expect(report.failure == nil)
    #expect(session.concealer.concealed[b1] != nil)
    #expect(session.concealer.concealed[onTwo] == nil)
    #expect(desktop.client.frames[onTwo] == CGRect(x: 100, y: 100, width: 300, height: 200))
    // Members keep all-or-nothing: the same refusal on a member stops the switch.
    var (strict, other) = try start(refusing: [b1])
    #expect((try? strict.showShown(desktop: other).get()) == nil)
  }

  @Test(arguments: [true, false])
  func refusedAttachedRehideKeepsTheRestoreAndReportsTheWindow(clamps: Bool) throws {
    var (session, desktop) = try start()
    let client = desktop.client
    let original = try #require(client.frames[onTwo])
    _ = try session.showShown(desktop: desktop).get()

    let exposed = clamps ? original.offsetBy(dx: 50, dy: 50) : original
    client.frames[onTwo] = exposed
    let moved = session.concealer.noteParkedMove(onTwo, frame: exposed, screens: desktop.screens)
    try #require(moved)
    if clamps {
      client.clamped[onTwo] = original
    } else {
      client.writes[onTwo] = 0
    }

    _ = try session.showShown(desktop: desktop).get()
    #expect(client.frames[onTwo] == original)
    #expect(session.concealer.concealed[onTwo]?.method == .unverified)
    #expect(session.concealer.concealed[onTwo]?.restore == original)
    let saved = try desktop.store.load().hidden.first { $0.window.id == onTwo }
    #expect(saved?.restore == original)
    let trouble = TroubleState(
      cooling: [], concealer: session.concealer, pending: [],
      stranded: session.stranded(desktop: desktop), name: { _ in "Notes" })
    #expect(trouble.unresolved == [onTwo: "Notes"])
  }
}

@Suite struct AttachedWindowHomeTests {
  @Test func aNewAttachedWindowJoinsTheSpaceShownWhereItOpened() {
    var model = SpaceModel(names: ["One", "Two"])
    let two = model.spaceOrder[1]
    var recovery = Recovery()
    let placed = recovery.adopt(
      w(5), key: key(5), as: .attach, attachedSpace: two, in: &model)
    #expect(!placed && model.spaceID(containing: w(5)) == two && model.isAttached(w(5)))
  }

  @Test func removingASpaceSendsItsSavedAttachedWindowsToTheDestination() throws {
    var config = Configuration(spaces: (1...3).map { .init(id: UInt64($0), name: "Space \($0)") })
    var model = SpaceModel(configuration: config)
    let s = config.spaceOrder
    var saved = RecoveryState()
    saved.spaces = [.init(id: s[1].rawValue, windows: [], attached: [key(9)])]
    var recovery = Recovery(saved)
    try config.removeSpaces([s[1]: s[0]])
    recovery.reconcile(&model, with: config, destinations: [s[1]: s[0]]) { _ in nil }
    _ = recovery.adopt(w(9), key: key(9), as: .attach, in: &model)
    #expect(model.spaceID(containing: w(9)) == s[0] && model.isAttached(w(9)))
  }
}
