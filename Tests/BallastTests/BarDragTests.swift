import AppKit
import BallastCore
import SwiftUI
import Testing

@testable import Ballast

private let dragged = WindowID(pid: 10, number: 1)
private let neighbor = WindowID(pid: 10, number: 2)
private let anchor = WindowID(pid: 50, number: 1)
private typealias Target = SpaceMiniature.Target

@MainActor
private struct Fixture {
  let model: SpaceModel
  let state: ObserverState
  let source, destination, empty: SpaceID
  let button: CGPoint
  let other: CGPoint
  let geometry: BarDropGeometry
  let buttons: [SpaceID: CGRect]
  let bar: CGRect
  let visible = CGRect(x: -1200, y: 0, width: 1200, height: 760)
  let placement: BarPlacement
  let map: SpaceMiniature

  init(
    layout: LayoutName = .stack, unlisted: WindowID? = nil, canvas: CGFloat = 0,
    grouped: Bool = false
  ) {
    _ = NSApplication.shared
    var model = SpaceModel(names: ["Dest", "Source", "Empty"])
    let (a, b, c) = (model.spaceOrder[1], model.spaceOrder[0], model.spaceOrder[2])
    (source, destination, empty) = (a, b, c)
    model.adopt(dragged, into: a)
    model.adopt(neighbor, into: a)
    model.adopt(anchor, into: b)
    if grouped { model.group(neighbor, with: dragged) }
    self.model = model
    var tracker = WindowTracker()
    tracker.reconcile(pid: 10, listed: [dragged, neighbor], alive: nil)
    tracker.reconcile(pid: 50, listed: [anchor], alive: nil)
    let map = SpaceMiniature(
      model: model, dragging: dragged, to: b, state: SpaceLayoutState(layout: .stack),
      input: LayoutInput(bounds: visible, windows: [anchor]))!
    self.map = map
    state = ObserverState(
      windows: model.spaces.flatMap { space in
        space.windows.map {
          WindowSummary(
            id: $0, app: "Terminal", title: "Build", name: tracker.name(of: $0),
            space: space.id, listed: $0 != unlisted)
        }
      },
      spaces: model.spaces.map {
        SpaceSummary(
          id: $0.id, name: $0.name, screen: 1, shown: $0.id == a, focused: $0.id == a,
          layout: $0.id == a ? layout : .stack, preview: $0.id == b ? map.preview : [])
      })
    placement = BarPlacement(
      window: state.windows.first { $0.id == dragged }!, space: state.spaces[0], state: state)
    bar = CGRect(x: -1200, y: 720, width: 1200, height: ScreenArea.barHeight + canvas)
    let rect = CGRect(x: 80, y: 6 + canvas, width: 60, height: 28)
    buttons = [a: rect.offsetBy(dx: -70, dy: 0), b: rect, c: rect.offsetBy(dx: 70, dy: 0)]
    button = CGPoint(x: rect.midX, y: rect.midY)
    other = CGPoint(x: rect.midX + 70, y: rect.midY)
    geometry = BarDropGeometry(
      button: rect, available: CGRect(x: 0, y: bar.height, width: 1200, height: 720), scale: 2)!
  }

  func drag(load: (@MainActor (BarPlacement) async -> SpaceMiniature?)? = nil) -> BarDrag {
    BarDrag(
      window: placement.window, state: state, buttons: buttons, bar: bar, visible: visible,
      scale: 2, ordersPanels: false, dwell: .zero,
      load: load ?? { placement in
        SpaceMiniature(
          model: model, dragging: dragged, to: placement.space.id,
          state: SpaceLayoutState(layout: .stack),
          input: LayoutInput(bounds: visible, windows: model.space(placement.space.id)!.windows))
      })
  }

  func held() async -> BarDrag {
    let gesture = drag()
    gesture.move(to: button)
    await gesture.pending?.value
    return gesture
  }

  func point(_ target: Target) -> CGPoint {
    let rect = geometry.map
    switch target {
    case .append: return CGPoint(x: geometry.strip.midX, y: geometry.strip.midY)
    case .before: return CGPoint(x: rect.minX + 4, y: rect.midY)
    case .after: return CGPoint(x: rect.maxX - 4, y: rect.midY)
    case .exchange: return CGPoint(x: rect.midX, y: rect.midY)
    }
  }
}

@MainActor private func end(_ drag: BarDrag, _ point: CGPoint) -> WindowAction? {
  drag.release(at: point, center: nil, centers: [])
}

@Suite @MainActor struct BarDragTests {
  @Test func menuAnchorsAndCaptionsShareTheSpacesRepeatNumbering() {
    let f = Fixture()
    var state = f.state
    let hidden = WindowID(pid: 21, number: 1)
    state.windows.insert(
      WindowSummary(id: hidden, app: "Notes", title: "Build", space: f.destination), at: 0)
    let placement = BarPlacement(window: f.placement.window, space: f.placement.space, state: state)
    // Only the Terminal window is in the preview, but Notes still takes the first number.
    #expect(placement.anchors.map(\.label) == ["Terminal — Build (2)"])
    #expect(placement.caption(.before(anchor)) == "Insert Before 2 · Terminal — Build (2)")
    #expect(placement.caption(.exchange(anchor)) == "Swap with 2 · Terminal — Build (2)")
    #expect(placement.caption(.after(WindowID(pid: 99, number: 9))) == "Insert After")
  }

  @Test func cancellingAGroupedHoverDoesNotReleaseTheInactiveMember() async throws {
    let f = Fixture(grouped: true)
    let gesture = await f.held()
    let point = f.point(.exchange(anchor))
    gesture.move(to: point)
    let host = try #require(gesture.panel?.contentView as? NSHostingView<BarDropCard>)
    #expect(host.rootView.projected == f.map.project(.exchange(anchor))?.preview)
    gesture.cancel()
    #expect(end(gesture, point) == nil)
    let quick = f.drag()
    quick.move(to: f.button)
    let action = try #require(end(quick, f.button))
    var model = f.model
    let step = WindowActions.plan(action, model: &model, context: .init())
    #expect(step == .send(dragged, from: f.source, at: 0, to: f.destination, follow: false))
    #expect(model.space(f.source)?.windows == [neighbor])
    #expect(model.space(f.source)?.stackGroups.isEmpty == true)
  }

  @Test func changedButtonCancelsLocalDragBeforeDelivery() {
    let fixture = Fixture()
    let targets = SpaceBarTargets()
    let bar = BarPresentation(config: .defaults)
    targets.setOrigin(.zero, for: bar)
    let rect = fixture.buttons[fixture.destination]
    targets.place(fixture.destination, in: bar, at: rect)
    let drag = fixture.drag()
    bar.drag = drag
    drag.move(to: fixture.button)
    targets.place(fixture.destination, in: bar, at: rect)
    #expect(drag.destination == fixture.destination)
    targets.place(fixture.destination, in: bar, at: nil)
    #expect(end(drag, fixture.button) == nil)
  }

  @Test func fastReleaseSendsOnlyOnceWithoutLoading() async {
    let f = Fixture()
    let drag = f.drag { _ in
      Issue.record("Quick send requested a miniature")
      return nil
    }
    drag.move(to: f.button)
    let task = drag.pending
    #expect(end(drag, f.button) == .sendWindow(dragged, to: f.destination))
    #expect(end(drag, f.button) == nil)
    await task?.value
    #expect(drag.panel == nil && drag.destination == nil)
  }

  @Test func heldReleaseMatchesVisibleProjectionAndMenu() async throws {
    let f = Fixture()
    #expect(f.placement.anchors.map(\.id) == [anchor])
    let cases: [(Target, String)] = [
      (.append, "Append"), (.before(anchor), "Insert Before"),
      (.after(anchor), "Insert After"), (.exchange(anchor), "Swap with"),
    ]
    for (target, label) in cases {
      let drag = await f.held()
      let gap = CGPoint(x: f.button.x, y: f.geometry.frame.minY - 1)
      drag.move(to: gap)
      let host = try #require(drag.panel?.contentView as? NSHostingView<BarDropCard>)
      #expect(host.rootView.target == nil)
      let p = f.point(target)
      drag.move(to: p)
      #expect(host.rootView.target == target && host.rootView.caption.hasPrefix(label))
      if target != .append { #expect(host.rootView.caption.contains("Terminal — Build")) }
      #expect(host.rootView.projected == f.map.project(target)?.preview)
      let expected = try #require(
        f.map.drop(target) { id in
          f.state.windows.first { $0.id == id }?.name
        })
      #expect(f.placement.drop(target, in: f.map) == expected)
      #expect(end(drag, p) == .drop(expected))
      #expect(drag.panel == nil && end(drag, p) == nil)
    }
  }

  @Test func neverSubstitutesADifferentReleaseTarget() async {
    let f = Fixture()
    for p in [f.point(.exchange(anchor)), f.other, CGPoint(x: 110, y: 39)] {
      let drag = await f.held()
      drag.move(to: f.point(.before(anchor)))
      #expect(end(drag, p) == nil && drag.panel == nil)
    }
  }

  @Test func changingSpacesRestartsDwellAndCanAppendToEmptySpace() async throws {
    let f = Fixture()
    let drag = await f.held()
    drag.move(to: f.other)
    #expect(drag.destination == f.empty && drag.panel == nil)
    await drag.pending?.value
    let host = try #require(drag.panel?.contentView as? NSHostingView<BarDropCard>)
    #expect(host.rootView.original.isEmpty && host.rootView.target == .append)
    guard case .drop(let drop) = end(drag, f.other) else {
      Issue.record("No drop")
      return
    }
    #expect(drop.from == f.source && drop.to == f.empty)
  }

  @Test func escapeExitAndInterruptedGestureAreTerminal() async throws {
    let f = Fixture()
    let escape = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
        keyCode: 53))
    let presentation = BarPresentation(config: .defaults)
    for stop in [0, 1, 2] {
      let drag = await f.held()
      presentation.drag = drag
      switch stop {
      case 0: drag.interrupt(escape)
      case 1: drag.move(to: CGPoint(x: 900, y: 700))
      default: presentation.endDrag()
      }
      drag.move(to: f.other)
      #expect(drag.cancelled && drag.panel == nil && drag.destination == nil)
      #expect(end(drag, f.other) == nil)
    }
  }

  @Test func onlyALiveDragConsumesEscape() throws {
    let f = Fixture()
    let escape = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
        keyCode: 53))
    var drag: BarDrag? = f.drag()
    let live = BarDrag.monitor(try #require(drag))
    #expect(live(escape) == nil && drag?.cancelled == true)
    #expect(live(escape) === escape)
    drag = f.drag()
    let leaked = BarDrag.monitor(try #require(drag))
    drag = nil
    #expect(leaked(escape) === escape)
  }

  @Test func closedWindowLostSpaceAndChangedDisplayCancel() async {
    let f = Fixture()
    var moved = f.state
    moved.spaces[0] = SpaceSummary(
      id: f.destination, name: "Dest", screen: 2, shown: false, focused: false, layout: .stack,
      preview: f.map.preview)
    var removed = f.state
    removed.spaces.removeFirst()
    var closed = f.state
    closed.windows.removeAll { $0.id == anchor }
    var lostSource = f.state
    lostSource.windows.removeAll { $0.id == dragged }
    for state in [moved, removed, closed, lostSource] {
      let drag = await f.held()
      drag.move(to: f.point(.exchange(anchor)))
      drag.validate(state)
      #expect(drag.cancelled && drag.panel == nil)
      #expect(end(drag, f.point(.exchange(anchor))) == nil)
    }
    var model = f.model
    model.adopt(WindowID(pid: 50, number: 9), into: f.destination)
    #expect(f.placement.matches(f.model) && !f.placement.matches(model))
  }

  @Test func unavailableTargetsNeverBecomeQuickSends() async {
    for f in [Fixture(layout: .floating), Fixture(unlisted: anchor), Fixture(unlisted: dragged)] {
      let drag = await f.held()
      let p = f.point(.exchange(anchor))
      drag.move(to: p)
      #expect(f.placement.drop(.exchange(anchor), in: f.map) == nil)
      #expect(end(drag, p) == nil)
    }
    let f = Fixture()
    let missing = f.drag { _ in nil }
    missing.move(to: f.button)
    await missing.pending?.value
    #expect(missing.cancelled && end(missing, f.button) == nil)
  }

  @Test func lateLoadCannotReopenOrReplaceACard() async throws {
    let f = Fixture()
    for stop in [0, 1, 2] {
      let (stream, started) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
      let drag = f.drag { placement in
        if placement.space.id == f.destination {
          await withCheckedContinuation { _ = started.yield($0) }
          return f.map
        }
        return SpaceMiniature(
          model: f.model, dragging: dragged, to: f.empty, state: SpaceLayoutState(layout: .stack),
          input: LayoutInput(bounds: f.visible, windows: []))
      }
      drag.move(to: f.button)
      let pending = drag.pending
      var iterator = stream.makeAsyncIterator()
      let resume = await iterator.next()
      switch stop {
      case 0: drag.cancel()
      case 1: #expect(end(drag, f.button) == .sendWindow(dragged, to: f.destination))
      default:
        drag.move(to: f.other)
        await drag.pending?.value
      }
      resume?.resume()
      await pending?.value
      if stop == 2 {
        let host = try #require(drag.panel?.contentView as? NSHostingView<BarDropCard>)
        #expect(host.rootView.space == "Empty")
        drag.cancel()
      } else {
        #expect(drag.cancelled && drag.panel == nil)
      }
    }
  }

  @Test func reorderAndSelfDropKeepSpaceOrderSemantics() async {
    let f = Fixture()
    let centers: [CGFloat] = [900, 950]
    let p = CGPoint(x: 990, y: 20)
    let reorder = f.drag()
    reorder.move(to: p)
    #expect(reorder.release(at: p, center: 990, centers: centers) == .reorder(dragged, to: 1))
    let own = await f.held()
    let button = CGPoint(x: 30, y: 20)
    own.move(to: button)
    #expect(own.destination == nil && own.panel == nil)
    #expect(own.release(at: button, center: 990, centers: centers) == nil)
  }

  @Test func autoHiddenBarKeepsInertCardBelowSlideCanvas() async throws {
    let f = Fixture(canvas: 30)
    let drag = await f.held()
    let panel = try #require(drag.panel)
    #expect(panel.ignoresMouseEvents && !panel.isVisible && !panel.canBecomeKey)
    #expect(panel.animationBehavior == .none && panel.styleMask.contains(.nonactivatingPanel))
    #expect(f.visible.contains(panel.frame) && panel.frame.maxY <= f.bar.minY)
    #expect(panel.frame.minX == f.bar.minX + f.geometry.frame.minX)
    #expect(panel.frame.maxY == f.bar.maxY - f.geometry.frame.minY)
    let p = f.point(.after(anchor))
    drag.move(to: p)
    let drop = try #require(f.placement.drop(.after(anchor), in: f.map))
    #expect(end(drag, p) == .drop(drop))
  }
}
