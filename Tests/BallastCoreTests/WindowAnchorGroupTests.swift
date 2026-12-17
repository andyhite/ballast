import CoreGraphics
import Testing

@testable import BallastCore

@Suite struct WindowAnchorGroupTests {
  private let fixture = SpaceTransitionTests()
  private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

  @Test func groupAndSharedSpanReadIndependentMaximaThroughMovesAndDetach() throws {
    var (session, desktop) = try fixture.start()
    let original = try #require(session.model.space(fixture.one)?.windows)
    let tall = original[0]
    let wide = original[1]
    let third = WindowID(pid: tall.pid, number: 3)
    let side = WindowID(pid: tall.pid, number: 4)
    for window in [third, side] {
      session.model.adopt(window, into: fixture.one)
      desktop.client.frames[window] = desktop.client.frames[tall]
    }
    var tracker = WindowTracker()
    tracker.reconcile(pid: tall.pid, listed: [tall, wide, third, side], alive: nil)
    let space = try #require(session.model.space(fixture.one))
    for (window, columns) in [(tall, 4), (wide, 2), (side, 1)] {
      var input = LayoutInput(bounds: bounds, windows: space.windows)
      input.preferences.gridColumns = columns
      session.commit(
        LayoutPass(
          space: space, screen: 1, role: .builtIn, layout: .grid, state: .init(), input: input))
      let name = try #require(tracker.name(of: window))
      let saved = session.updateAnchor(
        of: name, preserving: [.width, .height], tracker: tracker)
      try #require(saved)
    }
    let originals = session.anchors
    #expect(originals[tall] == WindowAnchor(width: 0.25, height: 1))
    #expect(originals[wide] == WindowAnchor(width: 0.5, height: 0.5))
    #expect(originals[third] == nil)
    session.model.group(wide, with: tall)
    session.model.group(third, with: tall)

    func projected(_ session: SpaceSession, in id: SpaceID) throws -> LayoutInput {
      let space = try #require(session.model.space(id))
      // Only the selection is listed; missing siblings still contribute their requests.
      let eligible = space.windows.filter { (space.stackGroup(containing: $0)?.active ?? $0) == $0 }
      var input = LayoutInput(bounds: bounds, windows: eligible)
      input.anchors = session.anchors
      _ = input.project(space.stackGroups)
      #expect(session.anchors == originals)
      return input
    }
    let shared = WindowAnchor(width: 0.5, height: 1)
    for member in [tall, wide, third] {
      session.model.selectInGroup(member)
      let input = try projected(session, in: fixture.one)
      #expect(input.windows == [tall, side])
      #expect(input.anchors[tall] == shared)
      #expect(input.anchor(for: [member, side]) == WindowAnchor(width: 1, height: 1))
    }
    session.model.reorderTile(wide, after: side)
    let reordered = try projected(session, in: fixture.one)
    #expect(reordered.windows == [side, tall])
    let model = session.model
    for destination in [fixture.three, fixture.two] {
      _ = try session.moveSpace(toDisplayOf: destination, desktop: desktop).get()
      #expect(session.model == model)
      #expect(try projected(session, in: fixture.one).anchors[tall] == shared)
    }

    session.model.removeSpace(fixture.one, into: fixture.two)
    #expect(try projected(session, in: fixture.two).anchors[tall] == shared)
    session.model.move(wide, to: fixture.three)
    #expect(try projected(session, in: fixture.three).anchors[wide] == originals[wide])
    #expect(try projected(session, in: fixture.two).anchor(for: [third]) == originals[tall])
    session.model.detachFromGroup(tall)
    let dissolved = try projected(session, in: fixture.two)
    #expect(dissolved.anchor(for: [third]) == nil)
    #expect(dissolved.anchor(for: [tall]) == originals[tall])
  }
}
