import CoreGraphics

/// The worker owns the drag, but some menu and layout actions run on the main thread.
package struct DragActionGate: Sendable {
  package init() {}

  /// A short drag can start and finish between two steps of a held resize.
  package private(set) var generation: UInt64 = 0
  package var window: WindowID? {
    didSet {
      if window != nil { generation &+= 1 }
    }
  }

  package func allows(
    dragging: WindowID? = nil, heldSince: UInt64? = nil, report: (String) -> Void
  ) -> Bool {
    if let window, window != dragging {
      InteractionTrace.current?.finish(.refused)
      report("Release the window before using this command.")
      return false
    }
    if let heldSince, heldSince != generation {
      InteractionTrace.current?.finish(.dropped)
      return false
    }
    return true
  }
}

/// Every hand drag that changes order, sizing or membership runs shared window actions.
public enum DragOutcome: Equatable, Sendable {
  /// Nothing changed: the drag ended where it started, or the move was Ballast's own.
  case none
  /// Run these actions with the dragged window focused.
  case run([WindowAction])
  /// Put the window back where its layout places it.
  case restore
  /// A float stays where it was dropped.
  case keep
}

/// Where a hand drag would land, for live feedback and for the drop itself.
public enum DropTarget: Equatable, Sendable {
  /// Swap or exchange with this tile.
  case tile(WindowID)
  /// Send to this Space Bar destination, whose frame is given.
  case spaceBar(SpaceID, CGRect)
  /// Move into the Space shown on another display.
  case display(SpaceID)
}

/// The release timer and AX geometry notifications share one sampling budget per gesture.
package struct DragSampler {
  package enum Step: Equatable {
    case release, hide, skip, readAX
    case preview(CGRect, CGPoint)
  }

  private var last: ContinuousClock.Instant?
  private var followUp = false
  private var missedPoll = false

  package init() {}

  package mutating func sample(
    _ drag: WindowDrag, notified: Bool, buttonDown: Bool, pointer: @autoclosure () -> CGPoint?,
    now: ContinuousClock.Instant = .now, liveFrame: (WindowID) -> CGRect?
  ) -> Step {
    guard buttonDown else { return .release }
    // Leave scheduling slack for a 240 Hz tick. A notification just after a poll
    // can signal a frame change that the poll didn't see.
    if let last, now - last < .milliseconds(3) {
      guard notified else { return .skip }
      followUp = true
      guard missedPoll else { return .skip }
      missedPoll = false
      return .readAX
    }
    guard let point = pointer() else { return .hide }
    let moved = point != drag.pointer
    if !notified && !moved && !followUp, let last, now - last < .milliseconds(32) {
      return .skip
    }
    last = now
    let frame = liveFrame(drag.window)
    missedPoll = frame == nil && !notified
    followUp = moved || (frame ?? drag.end) != drag.end
    if frame == nil && notified { return .readAX }
    return .preview(frame ?? drag.end, point)
  }
}

/// One hand drag of a managed window, in Accessibility coordinates.
public struct WindowDrag: Equatable, Sendable {
  public var window: WindowID
  /// Where Ballast last left the window.
  public var start: CGRect
  /// Each frame observed during the drag, ending with the frame at mouse-up.
  public var end: CGRect {
    willSet {
      guard history != .move, !FrameApplier.same(start, end) else { return }
      // A title-bar move can return one edge to its starting point as macOS changes the size.
      if movedBothEdges {
        history = .move
      } else if mouseDown == nil, !FrameApplier.same(end, newValue) || resizedEdges() != (nil, nil)
      {
        // Without the original press, retain an earlier grip or a distinct anchored frame.
        history = .resize
      }
    }
  }
  private enum Motion { case unknown, resize, move }
  private var history = Motion.unknown
  /// The pointer at the current sample.
  public var pointer: CGPoint
  private let mouseDown: CGPoint?

  public init(
    window: WindowID, start: CGRect, end: CGRect, pointer: CGPoint, mouseDown: CGPoint? = nil
  ) {
    self.window = window
    self.start = start
    self.end = end
    self.pointer = pointer
    self.mouseDown = mouseDown
  }

  /// A size limit can leave the pointer outside the window before the first AX notification.
  public var canStart: Bool {
    if let mouseDown {
      guard start.insetBy(dx: -Self.edgeSlop, dy: -Self.edgeSlop).contains(mouseDown) else {
        return false
      }
      if resizedEdges() != (nil, nil) { return true }
    }
    return end.insetBy(dx: -Self.edgeSlop, dy: -Self.edgeSlop).contains(pointer)
  }

  package func needsPreview(frame: CGRect, pointer: CGPoint, outline: WindowFrame?) -> Bool {
    end != frame || self.pointer != pointer || outline?.window != window || outline?.frame != frame
  }

  /// An unreadable drop cannot safely infer a swap or resize from an earlier frame.
  package mutating func finish(
    frame: Result<CGRect, FrameError>, pointer: CGPoint, space: SpaceID,
    tilePass: (SpaceID) -> Void, report: (WindowID) -> Void
  ) -> Bool {
    guard case .success(let frame) = frame else {
      tilePass(space)
      report(window)
      return false
    }
    end = frame
    self.pointer = pointer
    return true
  }

  /// An anchored edge resize adjusts the share even if the pointer overshoots a size limit.
  /// For a move, the pointer decides: a Space Bar destination sends there, another display
  /// moves into the Space it shows, another tile swaps, anywhere else puts the window back.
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
    let (width, height) = resizedEdges()
    if width != nil || height != nil {
      if floating { return .keep }
      var actions: [WindowAction] = []
      if let width { actions.append(.resize(.columns, by: end.width - start.width, edge: width)) }
      if let height {
        actions.append(.resize(.rows, by: end.height - start.height, edge: height))
      }
      return .run(actions)
    }
    let back: DragOutcome = floating ? .keep : .restore
    switch hit(
      space: space, frames: frames, floats: floats, floating: floating, displays: displays,
      spaceBar: spaceBar)
    {
    case .spaceBar(let target, _)?:
      return .run([.send(to: target, follow: false)])
    case .display(let target)?:
      return .run([move(to: target, from: space, displays)])
    case .tile(let target)?:
      // Floats are never Swap key targets, so a heading counts only tiles.
      let others = frames.filter { $0.window != window && !floats.contains($0.window) }
        .map { ($0.window, $0.frame) }
      let origin = frames.first { $0.window == window }?.frame ?? start
      if let heading = Heading.allCases.first(where: {
        WindowActions.nearest(from: origin, toward: $0, among: others) == target
      }) {
        return .run([.swap(heading)])
      }
      return .run([.exchange(target)])
    case nil:
      return back
    }
  }

  /// What the drop would land on right now, or nil when it would resize, change nothing,
  /// or put the window back. Shares `resolve`'s hit test, so the two agree.
  public func dropTarget(
    space: SpaceID, frames: [WindowFrame], floats: Set<WindowID>, floating: Bool,
    displays: [(SpaceID, CGRect)], spaceBar: [(SpaceID, CGRect)]
  ) -> DropTarget? {
    if FrameApplier.same(start, end) { return nil }
    let (width, height) = resizedEdges()
    if width != nil || height != nil { return nil }
    return hit(
      space: space, frames: frames, floats: floats, floating: floating, displays: displays,
      spaceBar: spaceBar)
  }

  /// `frames` with the dragged window where the drop left it, for a float that stays put: hit
  /// tests, keys and the miniature then see it without a pass. A window absent from `frames`
  /// (closed or moved away) stays absent.
  public func kept(in frames: [WindowFrame]) -> [WindowFrame] {
    frames.map { $0.window == window ? WindowFrame(window, end) : $0 }
  }

  private var movedBothEdges: Bool {
    let tolerance = FrameApplier.tolerance
    return (abs(end.minX - start.minX) > tolerance && abs(end.maxX - start.maxX) > tolerance)
      || (abs(end.minY - start.minY) > tolerance && abs(end.maxY - start.maxY) > tolerance)
  }

  private func resizedEdges() -> (width: ResizeEdge?, height: ResizeEdge?) {
    guard history != .move, !movedBothEdges else { return (nil, nil) }
    return (
      draggedEdge(
        startMin: start.minX, startMax: start.maxX, endMin: end.minX, endMax: end.maxX,
        grip: mouseDown?.x, pointer: pointer.x),
      draggedEdge(
        startMin: start.minY, startMax: start.maxY, endMin: end.minY, endMax: end.maxY,
        grip: mouseDown?.y, pointer: pointer.y)
    )
  }

  /// The pointer's destination for a move: Space Bar name, then another display, then a tile
  /// the window may swap with (none under a float, or when the window floats).
  private func hit(
    space: SpaceID, frames: [WindowFrame], floats: Set<WindowID>, floating: Bool,
    displays: [(SpaceID, CGRect)], spaceBar: [(SpaceID, CGRect)]
  ) -> DropTarget? {
    if let bar = spaceBar.first(where: { $0.1.contains(pointer) }) {
      return bar.0 == space ? nil : .spaceBar(bar.0, bar.1)
    }
    if let target = displays.first(where: { $0.0 != space && $0.1.contains(pointer) })?.0 {
      return .display(target)
    }
    if floating { return nil }
    var tile: WindowID?
    for entry in frames where entry.window != window && entry.frame.contains(pointer) {
      // A float covering the pointer is what the window was dropped on: floats never swap.
      if floats.contains(entry.window) { return nil }
      if tile == nil { tile = entry.window }
    }
    return tile.map(DropTarget.tile)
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

  /// Match the original grip to the edge that moved. Only fall back to the current pointer
  /// when neither the press nor an earlier resize was observed.
  private func draggedEdge(
    startMin: CGFloat, startMax: CGFloat, endMin: CGFloat, endMax: CGFloat,
    grip: CGFloat?, pointer: CGFloat
  ) -> ResizeEdge? {
    let tolerance = FrameApplier.tolerance
    let minMoved = abs(endMin - startMin) > tolerance
    let maxMoved = abs(endMax - startMax) > tolerance
    if minMoved == maxMoved { return nil }
    if let grip {
      guard abs(grip - (minMoved ? startMin : startMax)) <= Self.edgeSlop else { return nil }
    } else if history == .unknown, abs(pointer - (minMoved ? endMin : endMax)) > Self.edgeSlop {
      return nil
    }
    return minMoved ? .leading : .trailing
  }
}
