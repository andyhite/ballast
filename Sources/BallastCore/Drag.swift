import CoreGraphics

/// What a finished hand drag of a managed window means. Every outcome that changes order,
/// sizing or membership runs the shortcut catalog's action for it, so a drag and its key
/// behave the same.
public enum DragOutcome: Equatable, Sendable {
  /// Nothing changed: the drag ended where it started, or the move was Ballast's own.
  case none
  /// Run these catalog actions with the dragged window focused.
  case run([WindowAction])
  /// Exchange places with a tile no Swap key reaches from the dragged window.
  case exchange(WindowID)
  /// Put the window back where its layout places it.
  case restore
  /// A float stays where it was dropped.
  case keep
}

/// One drag of a managed window, read when the mouse button came up. All rectangles and the
/// pointer are Accessibility coordinates.
public struct WindowDrag: Equatable, Sendable {
  public var window: WindowID
  /// Where Ballast last left the window.
  public var start: CGRect
  /// Where the drag left it.
  public var end: CGRect
  /// The pointer when the button came up.
  public var pointer: CGPoint

  public init(window: WindowID, start: CGRect, end: CGRect, pointer: CGPoint) {
    self.window = window
    self.start = start
    self.end = end
    self.pointer = pointer
  }

  /// A size change with one edge held in place and the pointer on the opposite, moved edge
  /// resizes (floats keep theirs). A title-bar move shifts both edges or leaves the pointer
  /// inside the window, so a size macOS changed on the way is not a resize. Otherwise the
  /// pointer decides: a Space Bar destination sends there, another display moves into the
  /// Space it shows, another tile swaps, anywhere else puts the window back.
  /// - Parameters:
  ///   - space: the dragged window's Space.
  ///   - frames: where the last pass placed that Space's windows, the frames Swap keys choose
  ///     neighbours from.
  ///   - floats: that Space's floating windows.
  ///   - floating: the dragged window floats, or its Space shows Floating.
  ///   - displays: each shown Space and its display's frame, in Space order.
  ///   - spaceBar: each Space Bar destination's Space and frame.
  public func resolve(
    space: SpaceID, frames: [WindowFrame], floats: Set<WindowID>, floating: Bool,
    displays: [(SpaceID, CGRect)], spaceBar: [(SpaceID, CGRect)]
  ) -> DragOutcome {
    if FrameApplier.same(start, end) { return .none }
    let tolerance = FrameApplier.tolerance
    let width = end.width - start.width
    let height = end.height - start.height
    let resizesWidth = Self.dragsEdge(
      startMin: start.minX, startMax: start.maxX, endMin: end.minX, endMax: end.maxX,
      pointer: pointer.x)
    let resizesHeight = Self.dragsEdge(
      startMin: start.minY, startMax: start.maxY, endMin: end.minY, endMax: end.maxY,
      pointer: pointer.y)
    if resizesWidth || resizesHeight {
      if floating { return .keep }
      var actions: [WindowAction] = []
      if resizesWidth { actions.append(.resize(.columns, by: width)) }
      if resizesHeight { actions.append(.resize(.rows, by: height)) }
      return .run(actions)
    }
    let back: DragOutcome = floating ? .keep : .restore
    if let target = spaceBar.first(where: { $0.1.contains(pointer) })?.0 {
      return target == space ? back : .run([.send(to: target, follow: false)])
    }
    if let target = displays.first(where: { $0.0 != space && $0.1.contains(pointer) })?.0 {
      return .run([move(to: target, from: space, displays)])
    }
    // A float covering the pointer is what the window was dropped on: floats never swap.
    let under = frames.filter { $0.window != window && $0.frame.contains(pointer) }
    guard !floating, !under.contains(where: { floats.contains($0.window) }),
      let target = under.first?.window
    else { return back }
    let others = frames.filter { $0.window != window }.map { ($0.window, $0.frame) }
    let origin = frames.first { $0.window == window }?.frame ?? start
    if let heading = Heading.allCases.first(where: {
      WindowActions.nearest(from: origin, toward: $0, among: others) == target
    }) {
      return .run([.swap(heading)])
    }
    return .exchange(target)
  }

  /// Send and Follow to the display toward a heading when that reaches `target`'s display,
  /// else Send and Follow to `target` itself.
  private func move(to target: SpaceID, from space: SpaceID, _ displays: [(SpaceID, CGRect)])
    -> WindowAction
  {
    if let origin = displays.first(where: { $0.0 == space })?.1 {
      let others = displays.filter { $0.0 != space }
      if let heading = Heading.allCases.first(where: {
        WindowActions.nearest(from: origin, toward: $0, among: others) == target
      }) {
        return .sendToDisplay(heading, follow: true)
      }
    }
    return .send(to: target, follow: true)
  }

  /// How far outside a window's frame the pointer may be while resizing it by an edge.
  public static let edgeSlop: CGFloat = 12

  /// One axis changed size by moving a single edge, with the pointer on that edge.
  private static func dragsEdge(
    startMin: CGFloat, startMax: CGFloat, endMin: CGFloat, endMax: CGFloat, pointer: CGFloat
  ) -> Bool {
    let tolerance = FrameApplier.tolerance
    let minMoved = abs(endMin - startMin) > tolerance
    let maxMoved = abs(endMax - startMax) > tolerance
    if minMoved == maxMoved { return false }
    return abs(pointer - (minMoved ? endMin : endMax)) <= edgeSlop
  }
}
