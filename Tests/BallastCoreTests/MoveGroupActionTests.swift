import BallastCore
import CoreGraphics
import Testing

private let a = WindowID(pid: 1, number: 1)
private let b = WindowID(pid: 2, number: 1)
private let c = WindowID(pid: 3, number: 1)
private let d = WindowID(pid: 4, number: 1)
private let e = WindowID(pid: 5, number: 1)

/// Work: [d, a, b, c, e] with a, b, c stacked (active b); Other: empty.
private func makeModel() -> SpaceModel {
  var model = SpaceModel(names: ["Work", "Other"])
  for id in [d, a, b, c, e] { model.adopt(id) }
  model.group(b, with: a)
  model.group(c, with: b)
  model.selectInGroup(b)
  return model
}

private func plan(_ action: WindowAction, _ model: inout SpaceModel)
  -> ActionStep
{
  WindowActions.plan(action, model: &model, context: .init())
}

@Suite struct MoveGroupActionTests {
  let other = SpaceModel(names: ["Work", "Other"]).spaceOrder[1]

  @Test func sendDetachesOnlyTheChosenMember() {
    var model = makeModel()
    model.focus(b)
    let step = plan(.send(to: other, follow: false), &model)
    #expect(step == .send(b, from: model.spaceOrder[0], at: 2, to: other, follow: false))
    #expect(model.space(other)?.windows == [b])
    #expect(model.spaces[0].stackGroups.map(\.members) == [[a, c]])
    #expect(model.spaces[0].stackGroups[0].active == c)
  }

  @Test func sendingOneOfTwoDissolvesTheGroup() {
    var model = makeModel()
    model.ungroup(containing: a)
    model.group(c, with: a)
    _ = plan(.sendWindow(c, to: other), &model)
    #expect(model.spaces[0].stackGroups.isEmpty)
    #expect(model.spaces[0].windows == [d, a, b, e])
  }

  @Test func moveGroupKeepsUnitOrderAndSelection() {
    var model = makeModel()
    let before = model
    let step = plan(.moveGroup(a, to: other), &model)
    #expect(step == .send(b, from: model.spaceOrder[0], at: 1, to: other, follow: false))
    #expect(model.space(other)?.windows == [a, b, c])
    #expect(model.space(other)?.stackGroups == before.spaces[0].stackGroups)
    #expect(model.spaces[0].windows == [d, e])
    #expect(model.spaces[0].stackGroups.isEmpty)
    #expect(model.space(other)?.lastFocus == b)
    for id in [a, b, c] { #expect(model.spaceID(containing: id) == other) }
  }

  @Test func moveGroupAppendsAsOneRunToACrowdedSpace() {
    var model = makeModel()
    let existing = (10...12).map { WindowID(pid: 9, number: $0) }
    for id in existing { model.adopt(id, into: other) }
    _ = plan(.moveGroup(c, to: other), &model)
    #expect(model.space(other)?.windows == existing + [a, b, c])
    #expect(model.space(other)?.stackGroups.map(\.members) == [[a, b, c]])
  }

  @Test func moveGroupOfUngroupedWindowPlansNothing() {
    var model = makeModel()
    let before = model
    #expect(plan(.moveGroup(d, to: other), &model) == .none)
    #expect(model == before)
  }

  @Test func sameSpaceAndUnknownMovesChangeNothing() {
    var model = makeModel()
    let before = model
    #expect(plan(.moveGroup(a, to: model.spaceOrder[0]), &model) == .none)
    let unknown = SpaceModel(names: ["Work", "Other", "Missing"]).spaceOrder[2]
    #expect(plan(.moveGroup(a, to: unknown), &model) == .none)
    #expect(plan(.send(to: model.spaceOrder[0], follow: true), &model) == .none)
    #expect(model == before)
    #expect(model.moveGroup(containing: d, to: other) == false)
    #expect(model == before)
  }

  @Test func reorderOutOfGroupDetachesOnlyThatMember() {
    var model = makeModel()
    #expect(plan(.reorder(a, to: 4), &model) == .arrange)
    #expect(model.spaces[0].stackGroups.map(\.members) == [[b, c]])
  }

  @Test func noOpReorderKeepsTheGroup() {
    var model = makeModel()
    let before = model
    #expect(plan(.reorder(a, to: 1), &model) == .none)
    #expect(model == before)
  }

  @Test func swapDetachesBothOnlyWhenItSwaps() {
    var model = makeModel()
    model.focus(d)
    let before = model
    let context = ActionContext(
      frames: [
        WindowFrame(d, CGRect(x: 0, y: 0, width: 10, height: 10)),
        WindowFrame(b, CGRect(x: 20, y: 0, width: 10, height: 10)),
      ])
    #expect(WindowActions.plan(.swap(.left), model: &model, context: context) == .none)
    #expect(model == before)
    #expect(WindowActions.plan(.swap(.right), model: &model, context: context) == .arrange)
    #expect(model.spaces[0].stackGroups.map(\.members) == [[a, c]])
    #expect(model.spaces[0].windows == [b, a, c, d, e])
  }

  @Test func swapMainFallbackIsANoOpOnMainAndSkipsHiddenSiblings() {
    var model = makeModel()
    model.reorder(d, to: 4)
    model.focus(b)
    let before = model
    #expect(plan(.swapMain, &model) == .none)
    #expect(model == before)
    model.focus(e)
    #expect(plan(.swapMain, &model) == .arrange)
    #expect(model.spaces[0].windows.first == e)
    #expect(model.spaces[0].stackGroups.map(\.members) == [[a, c]])
    #expect(model.spaces[0].stackGroups.first?.active == c)
  }

  @Test func floatingAMemberDetachesIt() {
    var model = makeModel()
    model.focus(b)
    #expect(plan(.toggleFloat, &model) == .arrange)
    #expect(model.spaces[0].stackGroups.map(\.members) == [[a, c]])
    #expect(model.spaces[0].floating == [b])
  }

  @Test func focusAndResizeNeverDetach() {
    var model = makeModel()
    let groups = model.spaces[0].stackGroups
    model.focus(a)
    _ = plan(.focusNext, &model)
    _ = plan(.resize(.columns, by: 50), &model)
    #expect(model.spaces[0].stackGroups.map(\.members) == groups.map(\.members))
    #expect(model.spaces[0].windows == [d, a, b, c, e])
  }
}
