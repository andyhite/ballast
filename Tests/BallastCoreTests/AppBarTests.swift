import BallastCore
import CoreGraphics
import Testing

private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

/// One Space holding `count` windows of one app, the first focused; a second, empty Space.
private func space(_ count: Int) -> (SpaceModel, [WindowID], SpaceID, SpaceID) {
  var model = SpaceModel(names: ["One", "Two"])
  let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
  let ids = (0..<count).map { WindowID(pid: 40, number: $0) }
  for id in ids { model.adopt(id, into: one) }
  model.focus(ids[0])
  return (model, ids, one, two)
}

/// How `layout` places Space One's windows with its current focus target.
private func arrange(_ layout: LayoutName, _ model: SpaceModel, _ id: SpaceID) -> Arrangement {
  let space = model.space(id)!
  let input = LayoutInput(bounds: screen, windows: space.windows, floating: space.floating)
  return SpaceLayoutState(layout: layout).arrange(input, focus: space.lastFocus)
}

private func isSubsequence(_ part: [WindowID], of whole: [WindowID]) -> Bool {
  var rest = whole[...]
  for id in part {
    guard let i = rest.firstIndex(of: id) else { return false }
    rest = rest[(i + 1)...]
  }
  return true
}

@Suite struct AppBarTests {
  @Test func sameAppWindowsReadByTitleAndNeverTheSame() {
    let (_, ids, one, _) = space(5)
    let labels = AppBar.labels(
      zip(ids, ["Apple", "Apple", " ", "", "Apple"]).map { id, title in
        WindowSummary(id: id, app: id == ids.last ? "Notes" : "Safari", title: title, space: one)
      })
    #expect(labels == ["Apple (1)", "Apple (2)", "Safari (1)", "Safari (2)", "Apple (3)"])
    // A title that already reads like a number is never handed out twice.
    func numbered(_ titles: [String]) -> [String] {
      AppBar.labels(
        zip(ids, titles).map { WindowSummary(id: $0, app: "Preview", title: $1, space: one) })
    }
    #expect(
      numbered(["Doc", "Doc", "Doc (2)", "Doc"]) == ["Doc (1)", "Doc (3)", "Doc (2)", "Doc (4)"])
    let nested = numbered(["Doc", "Doc (1)", "Doc", "Doc (1)"])
    #expect(nested == ["Doc (2)", "Doc (1) (1)", "Doc (3)", "Doc (1) (2)"])
  }

  @Test func windowsMenuKeepsNumbersAfterStatusNotes() {
    let (_, ids, one, _) = space(2)
    let windows = ids.map {
      WindowSummary(id: $0, app: "Preview", title: "Doc", space: one, overflowed: true)
    }
    let labels = AppBar.labels(windows)
    #expect(AppBar.detail(windows[1], label: labels[1]) == "Preview: Doc — Off screen (2)")
  }

  @Test func middleTruncationCannotMergeDifferentNumberedTitles() {
    let (_, ids, one, _) = space(4)
    let start = String(repeating: "a", count: 50)
    let end = String(repeating: "z", count: 17)
    let windows = zip(ids, ["A", "A", "B", "B"]).map { id, middle in
      WindowSummary(id: id, app: "Preview", title: start + middle + end, space: one)
    }
    let labels = AppBar.labels(windows)
    #expect(labels.map { $0.suffix(3) } == ["(1)", "(2)", "(3)", "(4)"])
    let details = zip(windows, labels).map { AppBar.detail($0, label: $1) }
    #expect(Set(details.map(WindowSummary.menuText)).count == 4)
    #expect(Set(SpaceBar.labeled(windows).map { WindowSummary.menuText($0.label) }).count == 4)
  }

  @Test func aDropLandsWhereItsCentreReaches() {
    let centers: [CGFloat] = [10, 30, 50, 70]
    #expect(AppBar.dropPosition(of: 0, at: 55, centers: centers) == 2)
    #expect(AppBar.dropPosition(of: 0, at: 500, centers: centers) == 3)
    #expect(AppBar.dropPosition(of: 3, at: -5, centers: centers) == 0)
    #expect(AppBar.dropPosition(of: 1, at: 31, centers: centers) == 1)
  }

  // The inactive last icon, dragged far left: where a reorder would put it first.
  private let centers: [CGFloat] = [10, 30, 50]

  @Test func aDropOverItsOwnSpaceDoesNothing() {
    let (_, _, one, _) = space(3)
    #expect(AppBar.sendTarget(over: one, from: one) == nil)
    #expect(AppBar.drop(of: 2, from: one, over: one, at: -500, centers: centers) == .none)
  }

  @Test func aDropOverAnotherSpaceSendsOnlyThatWindowWithoutFollowing() {
    var (model, ids, one, two) = space(3)
    #expect(AppBar.sendTarget(over: two, from: one) == two)
    let drop = AppBar.drop(of: 2, from: one, over: two, at: -500, centers: centers)
    #expect(drop == .send(two))
    let step = WindowActions.plan(.sendWindow(ids[2], to: two), model: &model, context: .init())
    #expect(step == .send(ids[2], from: one, at: 2, to: two, follow: false))
    #expect(model.focusedSpace == one)
    #expect(model.focusTarget == ids[0])
    #expect(model.space(one)?.windows == [ids[0], ids[1]])
    #expect(model.space(two)?.windows == [ids[2]])
  }

  @Test func aDropOffTheSpaceBarReorders() {
    var (model, ids, one, _) = space(3)
    let drop = AppBar.drop(of: 2, from: one, over: nil, at: -500, centers: centers)
    #expect(drop == .reorder(0))
    let step = WindowActions.plan(.reorder(ids[2], to: 0), model: &model, context: .init())
    #expect(step == .arrange)
    #expect(model.space(one)?.windows == [ids[2], ids[0], ids[1]])
    #expect(AppBar.drop(of: 2, from: one, over: nil, at: nil, centers: centers) == .none)
  }

  @Test func theOwnSpaceIsKnownByIdentityNotName() {
    let model = SpaceModel(names: ["Work", "Work"])
    let (mine, other) = (model.spaceOrder[0], model.spaceOrder[1])
    #expect(AppBar.drop(of: 0, from: mine, over: mine, at: 0, centers: [0]) == .none)
    #expect(AppBar.drop(of: 0, from: mine, over: other, at: 0, centers: [0]) == .send(other))
    #expect(AppBar.sendTarget(over: other, from: mine) == other)
  }

  @Test func selectingAnObscuredMonocleWindowRaisesIt() {
    var (model, ids, one, _) = space(3)
    #expect(arrange(.monocle, model, one).overflow.contains(ids[2]))
    let step = WindowActions.plan(
      .focusWindow(ids[2]), model: &model, context: ActionContext(displays: [one: screen]))
    #expect(step == .focus(ids[2]))
    let after = arrange(.monocle, model, one)
    #expect(after.raised == ids[2])
    #expect(after.tiles.map(\.window) == [ids[2]])
  }

  @Test func selectingAScrolledOutWindowRevealsIt() {
    var (model, ids, one, _) = space(5)
    #expect(arrange(.scrolling, model, one).overflow.contains(ids[4]))
    let step = WindowActions.plan(
      .focusWindow(ids[4]), model: &model, context: ActionContext(displays: [one: screen]))
    #expect(step == .focus(ids[4]))
    #expect(arrange(.scrolling, model, one).tiles.map(\.window).contains(ids[4]))
  }

  @Test func selectingAWindowOfAHiddenSpaceShowsThatSpaceFocusedOnIt() {
    var (model, ids, one, two) = space(2)
    let other = WindowID(pid: 50, number: 1)
    let third = WindowID(pid: 50, number: 2)
    model.adopt(other, into: two)
    model.adopt(third, into: two)
    let step = WindowActions.plan(
      .focusWindow(third), model: &model, context: ActionContext(displays: [one: screen]))
    #expect(step == .show(two))
    #expect(model.focusTarget == third)
    #expect(model.space(one)?.lastFocus == ids[0])
  }

  @Test func selectingAnUnknownWindowDoesNothing() {
    var (model, _, _, _) = space(2)
    let before = model
    let step = WindowActions.plan(
      .focusWindow(WindowID(pid: 99, number: 9)), model: &model, context: ActionContext())
    #expect(step == .none)
    #expect(model == before)
  }

  @Test func reorderingPersistsAcrossEveryLayout() {
    var (model, ids, one, _) = space(4)
    model.setFloating(ids[1], true)
    let step = WindowActions.plan(.reorder(ids[3], to: 0), model: &model, context: .init())
    #expect(step == .arrange)
    let order = [ids[3], ids[0], ids[1], ids[2]]
    #expect(model.space(one)?.windows == order)
    for layout in LayoutName.all {
      let result = arrange(layout, model, one)
      for part in [result.tiles, result.floats] {
        #expect(isSubsequence(part.map(\.window), of: order), "\(layout)")
      }
      #expect(isSubsequence(result.overflow, of: order), "\(layout)")
      #expect(model.space(one)?.windows == order)
    }
    #expect(arrange(.stack, model, one).tiles.first?.window == ids[3])
  }

  @Test func reorderingToTheSamePlaceOrAnUnknownWindowArrangesNothing() {
    var (model, ids, _, _) = space(3)
    #expect(WindowActions.plan(.reorder(ids[0], to: -1), model: &model, context: .init()) == .none)
    #expect(WindowActions.plan(.reorder(ids[2], to: 9), model: &model, context: .init()) == .none)
    #expect(
      WindowActions.plan(
        .reorder(WindowID(pid: 99, number: 9), to: 0), model: &model, context: .init()) == .none)
    #expect(
      WindowActions.plan(.reorder(ids[2], to: 0), model: &model, context: .init()) == .arrange)
  }
}

@Test func overflowNoteOnlyForOffScreenWindows() {
  let id = WindowID(pid: 40, number: 0)
  let space = SpaceModel(names: ["One"]).spaceOrder[0]
  func note(active: Bool, overflowed: Bool) -> String? {
    AppBar.overflowNote(
      WindowSummary(id: id, app: "A", space: space, active: active, overflowed: overflowed))
  }
  #expect(note(active: false, overflowed: true) == "Off screen")
  #expect(note(active: true, overflowed: true) == nil, "focused overflow shows over the work area")
  #expect(note(active: false, overflowed: false) == nil)
}
