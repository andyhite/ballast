import CoreGraphics
import Testing

@testable import BallastCore

private let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let ids = (0..<5).map { WindowID(pid: 700, number: $0) }
private let target = ids[1]
private let other = ids[3]

private func model(grouped: Bool = true) -> SpaceModel {
  var model = SpaceModel(names: ["Main"])
  for id in ids where grouped || id != other { model.adopt(id) }
  model.focus(target)
  if grouped { model.group(other, with: target) }
  return model
}

private func input(_ space: Space) -> LayoutInput {
  var input = LayoutInput(bounds: area, windows: space.windows, floating: space.floating)
  input.preferences.trackGroupSize = 2
  input.displayRight = true
  return input
}

private func pass(
  _ model: SpaceModel, _ layout: LayoutName, state: SpaceLayoutState = SpaceLayoutState(),
  adjust: (inout SpaceLayoutState, inout LayoutInput) -> Void = { _, _ in }
) -> LayoutPass {
  let space = model.spaces[0]
  return LayoutPass(
    space: space, screen: 1, layout: layout, state: state, input: input(space), adjust: adjust)
}

private func selecting(_ window: WindowID, in frames: [WindowFrame]) -> [WindowFrame] {
  frames.map { WindowFrame($0.window == target ? window : $0.window, $0.frame) }
}

@Suite struct StackGroupSlotTests {
  @Test(arguments: [LayoutName.stack, .grid, .bsp, .track, .scrolling, .monocle])
  func oneSlotInBothLiveAndHiddenLayouts(_ layout: LayoutName) {
    var grouped = model()
    let plain = model(grouped: false)
    let reference = pass(plain, layout)
    let preview = reference.state.preview(of: plain.spaces[0], input: input(plain.spaces[0]))
    var state = SpaceLayoutState()
    for active in [other, target] {
      grouped.selectInGroup(active)
      let space = grouped.spaces[0]
      let actual = pass(grouped, layout, state: state)
      #expect(space.windows == [ids[0], target, other, ids[2], ids[4]])
      #expect(actual.placed == selecting(active, in: reference.placed))
      #expect(actual.overflow == reference.overflow)
      #expect(actual.raised == (reference.raised == target ? active : reference.raised))
      #expect(actual.state == reference.state)
      let hidden = actual.state.preview(of: space, input: input(space))
      #expect(hidden == selecting(active, in: preview))
      if layout == .monocle { #expect(actual.placed.map(\.window) == [active]) }
      if layout == .track {
        #expect(actual.state.trackSizing.tracks.map { $0.shares.count } == [2, 2])
      }
      state = actual.state
    }
  }

  @Test func monocleUsesTheSelectionEvenWhenTheLastFocusedSiblingIsInactive() {
    var grouped = model()
    grouped.setFloating(ids[4], true)
    grouped.focus(ids[2])
    grouped.focus(other)
    grouped.focus(ids[4])
    grouped.selectInGroup(target)
    let shown = pass(grouped, .monocle)
    #expect(shown.raised == ids[4])
    #expect(shown.placed.map(\.window) == [target, ids[4]])
    #expect(shown.overflow == [ids[0], ids[2]])
  }

  @Test(arguments: [LayoutName.stack, .bsp, .track, .scrolling])
  func resizeAndMaximizeFollowTheSlotWithoutMovingNeighbors(_ layout: LayoutName) throws {
    var grouped = model()
    let initial = pass(grouped, layout)
    let resized = pass(grouped, layout, state: initial.state) { state, input in
      state.resize(other, axis: .columns, by: 70, in: &input)
    }
    let before = try #require(initial.placed.first { $0.window == other })
    let after = try #require(resized.placed.first { $0.window == other })
    #expect(after.frame.width == before.frame.width + 70)
    let enlarged = pass(grouped, layout, state: resized.state) { state, input in
      state.toggleMaximize(other, frame: input.frames[other])
    }
    #expect(enlarged.raised == other)
    #expect(enlarged.placed.contains(WindowFrame(other, area)))
    grouped.focus(target)
    let switched = pass(grouped, layout, state: enlarged.state)
    #expect(switched.raised == target)
    #expect(switched.placed.contains(WindowFrame(target, area)))
    let restored = pass(grouped, layout, state: switched.state) { state, _ in
      state.toggleMaximize(target)
    }
    #expect(restored.state == resized.state)
    #expect(selecting(other, in: restored.placed) == resized.placed)
    #expect(restored.overflow == resized.overflow)
    if layout == .scrolling {
      let screen = ScreenArea(id: 1, frame: area, visible: area, primaryHeight: area.height)
      #expect(switched.state.scrollSizing.anchor == target)
      #expect(Set(switched.state.scrollSizing.widths.keys) == [target])
      let slide = switched.slide(
        from: enlarged.state, current: [target: .zero], screen: screen, concealed: [:])
      #expect(slide == nil)
    }
  }

  @Test func crossingATrackBoundaryReordersOneIntactSlot() {
    var grouped = model()
    grouped.group(ids[4], with: ids[2])
    grouped.reorderTile(other, after: ids[2])
    #expect(grouped.spaces[0].windows == [ids[0], ids[2], ids[4], target, other])
    #expect(pass(grouped, .track).placed.map(\.window) == [ids[0], ids[4], other])
    #expect(grouped.focusTarget == other)
  }
}
