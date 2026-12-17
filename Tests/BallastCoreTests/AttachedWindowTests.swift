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
