import BallastCore
import CoreGraphics
import Testing

// Two windows of one app, so moves and focus must follow identity, not the app.
private let finder1 = WindowID(pid: 10, number: 1)
private let finder2 = WindowID(pid: 10, number: 2)
private let safari = WindowID(pid: 20, number: 1)
private let notes = WindowID(pid: 30, number: 1)
/// A Space no model in these tests has.
private let unknownSpace = SpaceModel(names: Array(repeating: "Other", count: 8)).spaceOrder[7]

/// Space One holds finder1, safari and finder2 (focused in that order, finder1 last);
/// Space Two is empty.
private func twoSpaces() -> (SpaceModel, SpaceID, SpaceID) {
  var model = SpaceModel(names: ["One", "Two"])
  let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
  for window in [finder1, safari, finder2] { model.adopt(window, into: one) }
  for window in [finder2, safari, finder1] { model.focus(window) }
  return (model, one, two)
}

/// Stack-like frames: finder1 fills the left half, safari and finder2 stack on the right.
private let stackFrames = [
  WindowFrame(finder1, CGRect(x: 0, y: 0, width: 500, height: 800)),
  WindowFrame(safari, CGRect(x: 500, y: 0, width: 500, height: 400)),
  WindowFrame(finder2, CGRect(x: 500, y: 400, width: 500, height: 400)),
]

@Suite struct WindowActionsTests {
  @Test func sendLeavesFocusAtTheSource() {
    var (model, one, two) = twoSpaces()
    let step = WindowActions.plan(
      .send(to: two, follow: false), model: &model, context: ActionContext())
    #expect(step == .send(finder1, from: one, at: 0, to: two, follow: false))
    #expect(model.focusedSpace == one)
    #expect(model.focusTarget == safari)
    #expect(model.space(one)?.windows == [safari, finder2])
    #expect(model.space(two)?.windows == [finder1])
    #expect(model.space(two)?.lastFocus == finder1)
  }

  @Test func droppingAnInactiveWindowMovesOnlyThatWindow() {
    var (model, one, two) = twoSpaces()
    let step = WindowActions.plan(
      .sendWindow(finder2, to: two), model: &model, context: .init())
    #expect(step == .send(finder2, from: one, at: 2, to: two, follow: false))
    #expect(model.focusTarget == finder1)
    #expect(model.space(one)?.windows == [finder1, safari])
    #expect(model.space(two)?.windows == [finder2])
  }

  /// Planning only; SpaceTransitionTests shows the destination through the production path.
  @Test func sendAndFollowPlansTheMoveFromTheSource() {
    var (model, one, two) = twoSpaces()
    let step = WindowActions.plan(
      .send(to: two, follow: true), model: &model, context: ActionContext())
    #expect(step == .send(finder1, from: one, at: 0, to: two, follow: true))
    #expect(model.focusedSpace == one)
    #expect(model.space(one)?.lastFocus == safari)
    #expect(model.space(two)?.lastFocus == finder1)
  }

  @Test func sendFromTheLastWindowLeavesAnEmptySourceWithNothingToFocus() {
    var model = SpaceModel(names: ["One", "Two"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    model.adopt(notes, into: one)
    let step = WindowActions.plan(
      .send(to: two, follow: false), model: &model, context: ActionContext())
    #expect(step == .send(notes, from: one, at: 0, to: two, follow: false))
    #expect(model.focusTarget == nil)
    #expect(model.focusedSpace == one)
  }

  @Test func previousSpaceTogglesBack() {
    var model = SpaceModel(names: ["One", "Two", "Three"])
    let ids = model.spaceOrder
    #expect(WindowActions.plan(.showPreviousSpace, model: &model, context: .init()) == .none)
    model.focusSpace(ids[2])
    for expected in [ids[0], ids[2], ids[0]] {
      let step = WindowActions.plan(.showPreviousSpace, model: &model, context: .init())
      #expect(step == .show(expected))
      model.focusSpace(expected)
    }
    // Focusing a window elsewhere counts as a Space change too.
    model.adopt(notes, into: ids[1])
    model.focus(notes)
    #expect(
      WindowActions.plan(.showPreviousSpace, model: &model, context: .init()) == .show(ids[0]))
  }

  @Test func aRemovedPreviousSpaceIsNotADestination() {
    var model = SpaceModel(names: ["One", "Two"])
    let (one, two) = (model.spaceOrder[0], model.spaceOrder[1])
    model.focusSpace(two)
    model.focusSpace(one)
    model.removeSpace(two, into: one)
    #expect(model.previousSpace == nil)
    #expect(WindowActions.plan(.showPreviousSpace, model: &model, context: .init()) == .none)
    #expect(model.spaceOrder == [one])
  }

  @Test func directionalFocusFindsNeighboursAndStopsAtEdges() {
    var (model, _, _) = twoSpaces()
    let context = ActionContext(frames: stackFrames)
    #expect(WindowActions.plan(.focus(.right), model: &model, context: context) == .focus(safari))
    #expect(model.focusTarget == safari)
    #expect(WindowActions.plan(.focus(.down), model: &model, context: context) == .focus(finder2))
    #expect(WindowActions.plan(.focus(.left), model: &model, context: context) == .focus(finder1))
    // Edges: nothing further left, up or down of the full-height primary.
    for heading in [Heading.left, .up, .down] {
      #expect(WindowActions.plan(.focus(heading), model: &model, context: context) == .none)
    }
    #expect(model.focusTarget == finder1)
  }

  @Test func overlappingFloatsAreReachedInOrderNotByCoordinates() {
    var model = SpaceModel(names: ["One"])
    let float = CGRect(x: 100, y: 100, width: 300, height: 300)
    for window in [notes, safari, finder1] { model.adopt(window, floating: true) }
    model.focus(notes)
    let context = ActionContext(frames: [
      WindowFrame(notes, float),
      WindowFrame(safari, float),  // stacked exactly on notes
      WindowFrame(finder1, float.offsetBy(dx: 150, dy: 20)),  // overlapping, to the right
    ])
    #expect(WindowActions.plan(.focus(.right), model: &model, context: context) == .focus(finder1))
    model.focus(notes)
    #expect(WindowActions.plan(.focus(.up), model: &model, context: context) == .none)
    #expect(WindowActions.plan(.focusNext, model: &model, context: context) == .focus(safari))
    #expect(WindowActions.plan(.focusNext, model: &model, context: context) == .focus(finder1))
    #expect(WindowActions.plan(.focusNext, model: &model, context: context) == .focus(notes))
    #expect(WindowActions.plan(.focusPrevious, model: &model, context: context) == .focus(finder1))
  }

  @Test func nextReachesAWindowTheLayoutHid() {
    var (model, _, _) = twoSpaces()
    // finder2 overflowed: the last pass placed no frame for it.
    let context = ActionContext(frames: Array(stackFrames.prefix(2)))
    model.focus(safari)
    #expect(WindowActions.plan(.focus(.down), model: &model, context: context) == .none)
    #expect(WindowActions.plan(.focusNext, model: &model, context: context) == .focus(finder2))
    #expect(model.focusTarget == finder2)
  }

  @Test func focusStepsPastWindowsTheLastPassLeftOutInEitherDirection() {
    var (model, one, _) = twoSpaces()
    model.adopt(notes, into: one)
    let desktop = ScriptedDesktop(ScriptedClient([:]), screens: [])
    for arranged in [
      [finder1, finder2, notes], [safari, finder2, notes], [finder1, safari, finder2],
      [finder1, notes], [finder1], [],
    ] {
      var session = SpaceSession(model: model)
      session.reflows.arranged(one, arranged)
      for action in [WindowAction.focusNext, .focusPrevious] {
        let order = action == .focusNext ? arranged : Array(arranged.reversed())
        session.model.focus(order.first ?? finder1)
        if order.count < 2 {
          let before = session.model
          let (step, _) = session.beginAction(action, context: .init(), desktop: desktop)
          #expect(step == .none)
          #expect(session.model == before)
          continue
        }
        for target in order.dropFirst() + order.prefix(1) {
          let (step, _) = session.beginAction(action, context: .init(), desktop: desktop)
          #expect(step == .focus(target))
          #expect(session.model.focusTarget == target)
        }
      }
    }
  }

  @Test func swapExchangesOrderByIdentity() {
    var (model, one, _) = twoSpaces()
    let context = ActionContext(frames: stackFrames)
    #expect(WindowActions.plan(.swap(.right), model: &model, context: context) == .arrange)
    #expect(model.space(one)?.windows == [safari, finder1, finder2])
    #expect(model.focusTarget == finder1)
    #expect(WindowActions.plan(.swap(.left), model: &model, context: context) == .none)
  }

  @Test func exchangeRequiresTwoDifferentTilesInTheSameSpace() {
    var (model, _, two) = twoSpaces()
    model.adopt(notes, into: two)
    model.setFloating(safari, true)
    let before = model
    for target in [finder1, safari, notes] {
      #expect(WindowActions.plan(.exchange(target), model: &model, context: .init()) == .none)
    }
    let floating = ActionContext(layout: .floating)
    #expect(WindowActions.plan(.exchange(finder2), model: &model, context: floating) == .none)
    #expect(model == before)
  }

  @Test func swapSkipsFloatsButFocusStillReachesThem() {
    var (model, one, _) = twoSpaces()
    model.adopt(notes, into: one)
    model.setFloating(notes, true)
    model.focus(finder1)
    // The float is nearer finder1's right edge than safari is.
    let floatFrame = WindowFrame(notes, CGRect(x: 520, y: 100, width: 200, height: 200))
    let context = ActionContext(frames: stackFrames + [floatFrame])
    #expect(WindowActions.plan(.swap(.right), model: &model, context: context) == .arrange)
    #expect(model.space(one)?.windows == [safari, finder1, finder2, notes])
    #expect(WindowActions.plan(.focus(.right), model: &model, context: context) == .focus(notes))

    // A floating source swaps with nothing.
    let floated = model.space(one)?.windows
    #expect(WindowActions.plan(.swap(.left), model: &model, context: context) == .none)
    #expect(model.space(one)?.windows == floated)

    // A Space showing Floating swaps nothing, though focus still moves.
    model.focus(finder1)
    let floating = ActionContext(frames: context.frames, layout: .floating)
    #expect(WindowActions.plan(.swap(.right), model: &model, context: floating) == .none)
    #expect(model.space(one)?.windows == floated)
    #expect(WindowActions.plan(.focus(.right), model: &model, context: floating) == .focus(notes))
  }

  @Test func swapWithOnlyAFloatTowardTheHeadingChangesNothing() {
    var (model, one, _) = twoSpaces()
    model.adopt(notes, into: one)
    model.setFloating(notes, true)
    model.focus(finder1)
    // safari and finder2 overflowed: the float is the only window to the right.
    let context = ActionContext(frames: [
      stackFrames[0], WindowFrame(notes, CGRect(x: 520, y: 100, width: 200, height: 200)),
    ])
    #expect(WindowActions.plan(.swap(.right), model: &model, context: context) == .none)
    #expect(model.space(one)?.windows == [finder1, safari, finder2, notes])
    #expect(WindowActions.plan(.focus(.right), model: &model, context: context) == .focus(notes))
  }

  @Test func floatTogglesTheFocusedWindow() {
    var (model, one, _) = twoSpaces()
    #expect(WindowActions.plan(.toggleFloat, model: &model, context: .init()) == .arrange)
    #expect(model.space(one)?.floating == [finder1])
    #expect(WindowActions.plan(.toggleFloat, model: &model, context: .init()) == .arrange)
    #expect(model.space(one)?.floating == [])
  }

  @Test func emptySpacesHaveNothingToActOn() {
    var (model, _, two) = twoSpaces()
    model.focusSpace(two)
    let before = model
    let actions: [WindowAction] = [
      .focus(.left), .focusNext, .focusPrevious, .swap(.right), .resize(.columns, by: 50),
      .toggleFloat, .send(to: model.spaceOrder[0], follow: true),
      .sendToDisplay(.left, follow: false),
    ]
    for action in actions {
      #expect(
        WindowActions.plan(action, model: &model, context: ActionContext(frames: stackFrames))
          == .none)
    }
    #expect(model == before)
    // An empty Space can still be shown.
    #expect(WindowActions.plan(.showSpace(two), model: &model, context: .init()) == .show(two))
  }

  @Test func invalidDestinationsChangeNothing() {
    var (model, one, _) = twoSpaces()
    let before = model
    let gone = unknownSpace
    let actions: [WindowAction] = [
      .send(to: gone, follow: true), .send(to: one, follow: false), .showSpace(gone),
      .showSpaceAt(-1), .showSpaceAt(2), .focusDisplay(.right), .sendToDisplay(.left, follow: true),
      .resize(.rows, by: .infinity), .resize(.columns, by: 0),
    ]
    for action in actions {
      #expect(WindowActions.plan(action, model: &model, context: .init()) == .none)
    }
    #expect(model == before)
    #expect(
      WindowActions.plan(.showSpaceAt(1), model: &model, context: .init())
        == .show(model.spaceOrder[1]))
  }

  @Test func displayActionsTargetTheSpaceEachDisplayShows() {
    var model = SpaceModel(names: ["Left", "Right", "Hidden"])
    let ids = model.spaceOrder
    model.adopt(finder1, into: ids[0])
    model.adopt(finder2, into: ids[1])
    let displays = [
      ids[0]: CGRect(x: 0, y: 0, width: 1440, height: 900),
      ids[1]: CGRect(x: 1440, y: -200, width: 2560, height: 1440),
    ]
    let context = ActionContext(displays: displays)
    #expect(
      WindowActions.plan(.focusDisplay(.right), model: &model, context: context) == .show(ids[1]))
    #expect(WindowActions.plan(.focusDisplay(.left), model: &model, context: context) == .none)
    #expect(
      WindowActions.plan(.sendToDisplay(.right, follow: false), model: &model, context: context)
        == .send(finder1, from: ids[0], at: 0, to: ids[1], follow: false))
    #expect(model.space(ids[1])?.windows == [finder2, finder1])
    #expect(model.space(ids[2])?.windows == [])
  }

  @Test func noActionInventsASpace() {
    let actions: [WindowAction] = [
      .focus(.right), .focusNext, .focusPrevious, .swap(.down), .resize(.rows, by: -40),
      .toggleFloat, .showSpace(unknownSpace), .showSpaceAt(5), .showPreviousSpace,
      .send(to: unknownSpace, follow: true), .focusDisplay(.up),
      .sendToDisplay(.down, follow: true), .setLayout(.grid, for: unknownSpace),
      .saveLayout(unknownSpace), .restoreWindowLayouts, .toggleTiling,
    ]
    for action in actions {
      var (model, _, _) = twoSpaces()
      let order = model.spaceOrder
      _ = WindowActions.plan(action, model: &model, context: ActionContext(frames: stackFrames))
      #expect(model.spaceOrder == order)
      #expect(Set(model.spaces.flatMap(\.windows)) == [finder1, finder2, safari])
    }
  }

  @Test func resizingKeepsMinimumSizes() {
    let (primary, column) = (finder1, safari)
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), windows: [primary, column],
      minimums: [primary: CGSize(width: 600, height: 40)])
    var state = SpaceLayoutState(layout: .stack)
    state.resize(column, axis: .columns, by: 300, in: &input)
    var tiles = state.arrange(input, focus: nil).tiles
    #expect(tiles[0].frame.width >= 600)
    state.resize(primary, axis: .columns, by: 1000, in: &input)
    tiles = state.arrange(input, focus: nil).tiles
    #expect(tiles[1].frame.width == LayoutGeometry.minimumTile.width)
    #expect(tiles[0].frame.width == 1000 - LayoutGeometry.minimumTile.width)
    // Stack's column has no height of its own to change.
    let rows = state.resize(column, axis: .rows, by: 100, in: &input)
    #expect(rows == false)
  }

  @Test func resizingAFloatStaysBetweenItsMinimumAndTheWorkArea() {
    var input = LayoutInput(
      bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), windows: [notes, safari],
      floating: [notes], minimums: [notes: CGSize(width: 250, height: 150)],
      frames: [notes: CGRect(x: 100, y: 100, width: 300, height: 200)])
    var state = SpaceLayoutState(layout: .stack)
    let narrowed = state.resize(notes, axis: .columns, by: -200, in: &input)
    #expect(narrowed)
    #expect(input.frames[notes] == CGRect(x: 100, y: 100, width: 250, height: 200))
    state.resize(notes, axis: .rows, by: 2000, in: &input)
    #expect(input.frames[notes] == CGRect(x: 100, y: 0, width: 250, height: 800))
    #expect(state.arrange(input, focus: nil).floats == [WindowFrame(notes, input.frames[notes]!)])
  }

  // twoSpaces focuses finder2, safari, finder1: finder1 now, safari before.
  @Test func focusLastTogglesBetweenTwoWindowsAcrossSpaces() {
    var (model, one, two) = twoSpaces()
    model.adopt(notes, into: two)
    model.focus(notes)
    let shown = [one: CGRect(x: 0, y: 0, width: 1, height: 1)]
    #expect(
      WindowActions.plan(.focusLast, model: &model, context: .init(displays: shown))
        == .focus(finder1))
    #expect(model.focusedSpace == one)
    #expect(
      WindowActions.plan(.focusLast, model: &model, context: .init(displays: shown)) == .show(two))
    #expect(model.focusTarget == notes)
  }

  @Test func switchingSpacesRecordsFocusOnlyOnce() {
    var (model, one, two) = twoSpaces()
    model.adopt(notes, into: two)
    model.focusSpace(two)
    #expect(WindowActions.plan(.focusLast, model: &model, context: .init()) == .show(one))
    model.focusSpace(one)
    model.focus(finder1)
    #expect(WindowActions.plan(.focusLast, model: &model, context: .init()) == .show(two))
  }

  @Test func swapMainSkipsAnUnplacedFirstWindow() {
    var (model, one, _) = twoSpaces()
    model.focus(finder2)
    let stack = ActionContext(frames: Array(stackFrames.dropFirst()), layout: .stack)
    #expect(WindowActions.plan(.swapMain, model: &model, context: stack) == .arrange)
    #expect(model.space(one)?.windows == [finder1, finder2, safari])
  }

  @Test func adoptionAndCloseLeaveNoPhantomHistory() {
    var (model, _, _) = twoSpaces()
    model.adopt(notes)
    #expect(model.previousWindow == safari)
    model.remove(safari)
    #expect(WindowActions.plan(.focusLast, model: &model, context: .init()) == .none)
  }

  @Test func failedFocusLastRollsHistoryBack() {
    var (model, _, _) = twoSpaces()
    let before = model
    let setup = SetupTracker()
    let (step, rollback) = WindowActions.begin(
      .focusLast, model: &model, setup: setup, context: .init())
    #expect(step == .focus(safari))
    var restored = setup
    rollback.restore(&model, &restored)
    #expect(model == before)
  }

  @Test func swapMainExchangesFocusedTileWithFirstTile() {
    var (model, one, _) = twoSpaces()
    model.setFloating(finder1, true)
    model.focus(finder2)
    let stack = ActionContext(layout: .stack)
    #expect(WindowActions.plan(.swapMain, model: &model, context: stack) == .arrange)
    #expect(model.space(one)?.windows == [finder1, finder2, safari])
    #expect(model.focusTarget == finder2)
    #expect(WindowActions.plan(.swapMain, model: &model, context: stack) == .none)
    #expect(
      WindowActions.plan(.swapMain, model: &model, context: ActionContext(layout: .bsp)) == .none)
    model.focus(finder1)
    #expect(WindowActions.plan(.swapMain, model: &model, context: stack) == .none)
  }
}
