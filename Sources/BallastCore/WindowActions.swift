import CoreGraphics

/// Report a backlog once, not once per discarded command.
package struct ActionAgeGate {
  static let limit: Duration = .seconds(1)
  private var dropping = false

  package init() {}

  package mutating func run(
    queuedAt: ContinuousClock.Instant, now: ContinuousClock.Instant = .now,
    report: (String) -> Void, dropped: () -> Void = {}, _ command: () -> Void
  ) {
    guard queuedAt.duration(to: now) <= Self.limit else {
      InteractionTrace.current?.finish(.expired)
      if !dropping { report("Dropped delayed key presses or commands.") }
      dropping = true
      return dropped()
    }
    dropping = false
    command()
  }
}

/// A direction on screen.
public enum Heading: Sendable, CaseIterable {
  case left, right, up, down
}

/// The side of a window a drag resized along one axis: leading is left or top, trailing is
/// right or bottom.
public enum ResizeEdge: Sendable {
  case leading, trailing
}

/// Every window and Space operation, whichever menu, bar or key starts it. Each acts on
/// identities (window and Space IDs); coordinates only choose a neighbour.
public enum WindowAction: Equatable, Sendable {
  /// Focuses the nearest window of the focused Space toward a heading.
  case focus(Heading)
  /// Focuses the next or previous window in Space order, wrapping. Reaches windows the
  /// layout had no room for, which are revealed on focus.
  case focusNext, focusPrevious
  /// Focuses one window wherever it is; a Space no display shows is shown first. A window
  /// the layout hid or obscured is revealed or raised, as for any focus.
  case focusWindow(WindowID)
  /// Focuses the window focused before the current one, wherever it is, as `focusWindow`
  /// does; repeating toggles between the two.
  case focusLast
  /// Opens or dismisses the window picker on the focused display.
  case toggleOverview
  /// Starts a side-by-side comparison of the focused window, or ends the active one.
  case toggleCompare
  /// Opens the nickname editor for the focused Space's focus target.
  case renameFocusedWindow
  /// Opens the eligible targets for the focused window.
  case groupWith
  /// Move only the source into the target's tile and select it.
  case groupWindow(WindowID, with: WindowID)
  /// Menus identify a member; shortcuts use the current focus target.
  case cycleMember(WindowID?, StackGroup.Direction)
  case detachWindow(WindowID?)
  case ungroup(WindowID?)
  case moveFocusedGroup(to: SpaceID)
  /// Moves a window to a position (clamped) in its Space's order, which every layout reads.
  case reorder(WindowID, to: Int)
  /// Exchanges the focused window's place in Space order with its neighbour toward a heading.
  case swap(Heading)
  /// A hand drop can reach a tile that isn't a neighbour in any direction.
  case exchange(WindowID)
  /// Stack layout: exchanges the focused tile with the main one (the first tile in order).
  /// Floats, other layouts and the main window itself plan nothing.
  case swapMain
  /// Grows the focused window by points along an axis (`.columns` is width); negative shrinks.
  /// `edge` is the side a drag moved; nil lets the layout choose, as the resize keys do.
  case resize(GridLayout.Axis, by: CGFloat, edge: ResizeEdge? = nil)
  /// Floats the focused window, or tiles it again.
  case toggleFloat
  case showSpace(SpaceID)
  /// Shows the Space at a 0-based position in Space order.
  case showSpaceAt(Int)
  /// Steps through Spaces on the focused display, stopping at either end.
  case showSpaceBefore, showSpaceAfter
  /// Shows the Space focused before the current one; repeating toggles back.
  case showPreviousSpace
  /// Moves the focused window to a Space. Without `follow`, focus stays at the source.
  case send(to: SpaceID, follow: Bool)
  /// Drops an App Bar item onto a Space without first raising the dragged window.
  case sendWindow(WindowID, to: SpaceID)
  /// Moves the whole stack containing a window to a Space, keeping its order and selection.
  /// Plans nothing for an ungrouped or unknown window. The only action that moves hidden siblings.
  case moveGroup(WindowID, to: SpaceID)
  /// Commits the highlighted miniature position without following the window.
  indirect case drop(SpaceDrop)
  /// Focuses the Space shown on the display toward a heading.
  case focusDisplay(Heading)
  /// Sends the focused window to the Space shown on the display toward a heading.
  case sendToDisplay(Heading, follow: Bool)
  /// Moves the focused Space, not its individual windows, to the adjacent display.
  case moveSpaceToDisplay(Heading)
  /// Shows a Space in a layout for this setup session; nothing is saved.
  case setLayout(LayoutName, for: SpaceID)
  /// Save to This Setup: keeps a Space's temporary layout and display assignment.
  case saveLayout(SpaceID)
  /// `setLayout` and `saveLayout` for whichever Space has focus when the key is pressed.
  case setFocusedLayout(LayoutName)
  case saveFocusedLayout
  /// Shows the focused Space in the next layout, for this setup session.
  case cycleLayout
  /// Enters Monocle, or returns to the layout Monocle was entered from.
  case toggleMonocle
  /// Enlarges the focused window over the work area, or restores it. Not a layout.
  case toggleMaximize
  /// Track layout: moves the focused window into the neighbouring track.
  case groupTrack(TrackLayout.Direction)
  /// Track layout: gives the focused window a track of its own.
  case splitTrack
  /// Track layout: switches tracks between columns and rows.
  case rotateTracks
  /// Resets temporary layouts, sizes, maximize, tracks and display overrides to the saved setup.
  case restoreWindowLayouts
  /// Pauses tiling, or resumes it. Pausing keeps the model and moves nothing.
  case toggleTiling
  /// Selects the axes a window keeps across layout changes; empty removes the anchor. Menus
  /// name the window; nil is the focused window (shortcuts).
  case preserve(WindowName?, WindowAnchor.Axes)
  /// Opens the anchor details for the focused window.
  case inspectAnchor
}

/// What the desktop does after `WindowActions.plan` changed the model.
public enum ActionStep: Equatable, Sendable {
  /// Nothing: an edge, an empty Space or an invalid destination.
  case none
  /// Give `window` focus (the model already did), revealing it if the layout hid it.
  case focus(WindowID)
  /// Show the Space on its display and focus its focus target.
  case show(SpaceID)
  /// Move the focused Space onto the display currently showing this Space.
  case moveSpace(toDisplayOf: SpaceID)
  /// The model moved the window from `from` (at `position`) to `to`; hide or show it,
  /// putting it back on failure.
  case send(WindowID, from: SpaceID, at: Int, to: SpaceID, follow: Bool)
  /// Validate the live desktop before committing either Space's new order.
  indirect case drop(SpaceDrop)
  /// Order or floating changed: arrange the focused Space again.
  case arrange
  /// Resize the window in its layout (see `SpaceLayoutState.resize`).
  case resize(WindowID, GridLayout.Axis, by: CGFloat, edge: ResizeEdge? = nil)
}

/// What the desktop looks like for choosing neighbours.
public struct ActionContext: Equatable, Sendable {
  /// Where the last pass placed the focused Space's windows, tiles and floats.
  public var frames: [WindowFrame]
  /// Each shown Space and its display's frame.
  public var displays: [SpaceID: CGRect]
  /// Assignments include the hidden Spaces on each display.
  public var resolution: SpaceResolution?
  /// The effective layout, including a temporary choice for this Space.
  public var layout: LayoutName
  /// Includes overflow and inactive stack members. Nil until the first pass.
  var arranged: Set<WindowID>?

  public init(
    frames: [WindowFrame] = [], displays: [SpaceID: CGRect] = [:],
    resolution: SpaceResolution? = nil, layout: LayoutName = .stack
  ) {
    self.frames = frames
    self.displays = displays
    self.resolution = resolution
    self.layout = layout
  }
}

/// What an action may change before the desktop confirms it: the model (focused and previous
/// Space, each Space's focus history, order, membership and floats) and the Space each display
/// shows. Taken before the model changes, so a failed switch or send puts all of it back.
/// Hidden-window records are not part of it: what the desktop did stays recorded.
public struct ActionRollback: Equatable, Sendable {
  public let model: SpaceModel
  public let visible: [ScreenRole: SpaceID]
  var panes: CompareSession.Panes?
  var anchors: [WindowID: WindowAnchor]?
  /// A pair can dissolve in either order. Keep the action's source until the move commits.
  package var detached: [WindowID] = []

  public init(model: SpaceModel, setup: SetupTracker) {
    self.model = model
    visible = setup.visible
  }

  package mutating func noteDetachment(_ window: WindowID) {
    guard let space = model.spaceID(containing: window).flatMap(model.space),
      space.stackGroup(containing: window) != nil
    else { return }
    detached.append(window)
  }

  public func restore(_ model: inout SpaceModel, _ setup: inout SetupTracker) {
    model = self.model
    for space in visible.values { setup.show(space) }
  }
}

public enum WindowActions {
  /// Points one Wider, Narrower, Taller or Shorter step resizes by.
  public static let resizeStep: CGFloat = 50

  /// A no-change step ends a held resize, but only a failed placement refuses the command.
  package static func adjustFocused<Target, Failure>(
    settling: Bool, target: @autoclosure () -> Target?, unavailable: () -> Void,
    place: (Target, inout [Failure]) -> Bool, finish: ([Failure]) -> Void
  ) -> Bool {
    guard !settling, let target = target() else {
      InteractionTrace.current?.finish(.refused)
      unavailable()
      return false
    }
    var failures: [Failure] = []
    let changed = place(target, &failures)
    if !failures.isEmpty { InteractionTrace.current?.finish(.refused) }
    finish(failures)
    return changed && failures.isEmpty
  }

  /// `plan`, with the state to put back if the desktop cannot carry the step out.
  public static func begin(
    _ action: WindowAction, model: inout SpaceModel, setup: SetupTracker, context: ActionContext
  ) -> (ActionStep, ActionRollback) {
    var rollback = ActionRollback(model: model, setup: setup)
    let step = plan(action, model: &model, context: context) { window in
      rollback.noteDetachment(window)
    }
    return (step, rollback)
  }

  /// Applies `action` to `model` and returns what the desktop must do. The model changes only
  /// in focus, window order, floating and membership: no Space is ever created or removed
  /// and no saved setup is read or written. Layout actions and `restoreWindowLayouts` change no
  /// model and plan nothing here.
  public static func plan(_ action: WindowAction, model: inout SpaceModel, context: ActionContext)
    -> ActionStep
  {
    plan(action, model: &model, context: context) { _ in }
  }

  private static func plan(
    _ action: WindowAction, model: inout SpaceModel, context: ActionContext,
    detaching: (WindowID) -> Void
  ) -> ActionStep {
    let focused = model.focusedSpace
    let window = model.focusTarget
    switch action {
    case .focus(let heading):
      guard let window, let target = neighbor(of: window, toward: heading, model, context),
        model.focus(target)
      else { return .none }
      return .focus(target)
    case .focusNext, .focusPrevious:
      guard let window, let windows = model.space(focused)?.windows, windows.count > 1,
        let i = windows.firstIndex(of: window)
      else { return .none }
      let step = action == .focusNext ? 1 : windows.count - 1
      var index = i
      for _ in 1..<windows.count {
        index = (index + step) % windows.count
        let target = windows[index]
        guard context.arranged?.contains(target) != false else { continue }
        model.focus(target)
        return .focus(target)
      }
      return .none
    case .focusWindow(let target):
      guard let space = model.memberSpaceID(containing: target), model.focus(target) else {
        return .none
      }
      return context.displays[space] == nil && space != focused ? .show(space) : .focus(target)
    case .groupWindow(let source, let target):
      guard context.layout != .floating, model.group(source, with: target) else { return .none }
      detaching(source)
      model.focus(source)
      return .arrange
    case .cycleMember(let member, let direction):
      guard context.layout != .floating, let id = member ?? window,
        let next = model.cycleGroup(containing: id, direction: direction)
      else { return .none }
      return plan(.focusWindow(next), model: &model, context: context)
    case .detachWindow(let member):
      guard context.layout != .floating, let id = member ?? window, model.detachFromGroup(id)
      else { return .none }
      detaching(id)
      return .arrange
    case .ungroup(let member):
      guard context.layout != .floating, let id = member ?? window, model.ungroup(containing: id)
      else { return .none }
      return .arrange
    case .reorder(let target, let position):
      guard let space = model.spaceID(containing: target).flatMap(model.space),
        space.windows.firstIndex(of: target) != min(max(position, 0), space.windows.count - 1),
        model.reorder(target, to: position)
      else { return .none }
      detaching(target)
      return .arrange
    case .swap(let heading):
      // Only tiles swap: a float neither moves in order nor is a target, as for a drop.
      guard let window, context.layout != .floating, let space = model.space(focused),
        !space.floating.contains(window),
        let target = neighbor(
          of: window, toward: heading, model, context, skipping: space.floating)
      else { return .none }
      return plan(.exchange(target), model: &model, context: context, detaching: detaching)
    case .exchange(let target):
      guard let window, context.layout != .floating, let space = model.space(focused),
        !space.floating.contains(window), !space.floating.contains(target),
        (space.stackGroup(containing: target)?.active ?? target) == target,
        model.swap(window, target)
      else { return .none }
      detaching(window)
      detaching(target)
      return .arrange
    case .focusLast:
      guard let target = model.previousWindow else { return .none }
      return plan(.focusWindow(target), model: &model, context: context)
    case .swapMain:
      // A stack's hidden members are never the main tile; its selected member stands for it.
      guard context.layout == .stack, let window, let space = model.space(focused),
        !space.floating.contains(window)
      else { return .none }
      func isTile(_ id: WindowID) -> Bool {
        !space.floating.contains(id) && (space.stackGroup(containing: id)?.active ?? id) == id
      }
      guard
        let main = context.frames.first(where: { isTile($0.window) })?.window
          ?? space.windows.first(where: isTile),
        model.swap(window, main)
      else { return .none }
      detaching(window)
      detaching(main)
      // A regular swap leaves the replacement after the survivors. Main must stay first.
      if let group = space.stackGroup(containing: main),
        let start = space.windows.firstIndex(of: group.members[0])
      {
        model.reorder(window, to: start)
      }
      return .arrange
    case .resize(let axis, let delta, let edge):
      guard let window, delta.isFinite, delta != 0 else { return .none }
      return .resize(window, axis, by: delta, edge: edge)
    case .toggleFloat:
      guard let window, let space = model.space(focused) else { return .none }
      model.setFloating(window, !space.floating.contains(window))
      detaching(window)
      return .arrange
    case .showSpace(let id):
      return model.space(id) == nil ? .none : .show(id)
    case .showSpaceAt(let position):
      let order = model.spaceOrder
      return order.indices.contains(position) ? .show(order[position]) : .none
    case .showSpaceBefore, .showSpaceAfter:
      guard let resolution = context.resolution, let role = resolution.spaces[focused]?.role,
        var index = model.spaces.firstIndex(where: { $0.id == focused })
      else { return .none }
      let step = action == .showSpaceAfter ? 1 : -1
      while model.spaces.indices.contains(index + step) {
        index += step
        let id = model.spaces[index].id
        if resolution.spaces[id]?.role == role { return .show(id) }
      }
      return .none
    case .showPreviousSpace:
      return model.previousSpace.flatMap(model.space).map { ActionStep.show($0.id) } ?? .none
    case .send(let target, let follow):
      return send(window, to: target, follow: follow, &model)
    case .sendWindow(let id, let target):
      return send(id, to: target, follow: false, &model)
    case .moveFocusedGroup(let target):
      guard let window else { return .none }
      return plan(.moveGroup(window, to: target), model: &model, context: context)
    case .moveGroup(let id, let target):
      guard context.layout != .floating else { return .none }
      return moveGroup(id, to: target, &model)
    case .drop(let drop):
      return drop.matches(model) ? .drop(drop) : .none
    case .focusDisplay(let heading):
      return display(toward: heading, model, context).map(ActionStep.show) ?? .none
    case .sendToDisplay(let heading, let follow):
      guard let target = display(toward: heading, model, context) else { return .none }
      return send(window, to: target, follow: follow, &model)
    case .moveSpaceToDisplay(let heading):
      guard let target = display(toward: heading, model, context) else { return .none }
      return .moveSpace(toDisplayOf: target)
    case .toggleOverview, .toggleCompare, .renameFocusedWindow, .groupWith, .setLayout,
      .saveLayout, .setFocusedLayout,
      .saveFocusedLayout, .cycleLayout, .toggleMonocle, .toggleMaximize, .groupTrack, .splitTrack,
      .rotateTracks, .restoreWindowLayouts, .toggleTiling, .preserve, .inspectAnchor:
      return .none
    }
  }

  /// The candidate nearest `origin` toward `heading`: its centre lies beyond `origin`'s that
  /// way, its far edge reaches past `origin`'s, and it overlaps `origin` across the heading.
  /// Ties go to the shortest distance along the heading, then across it, then the earliest.
  /// A candidate centred exactly on `origin` (a float stacked on it) is never a neighbour;
  /// next/previous reaches it.
  public static func nearest<ID>(
    from origin: CGRect, toward heading: Heading, among candidates: [(ID, CGRect)]
  ) -> ID? {
    let horizontal = heading == .left || heading == .right
    func along(_ r: CGRect) -> CGFloat {
      switch heading {
      case .left: origin.midX - r.midX
      case .right: r.midX - origin.midX
      case .up: origin.midY - r.midY
      case .down: r.midY - origin.midY
      }
    }
    func beyond(_ r: CGRect) -> Bool {
      switch heading {
      case .left: r.minX < origin.minX
      case .right: r.maxX > origin.maxX
      case .up: r.minY < origin.minY
      case .down: r.maxY > origin.maxY
      }
    }
    func overlaps(_ r: CGRect) -> Bool {
      horizontal
        ? r.minY < origin.maxY && r.maxY > origin.minY
        : r.minX < origin.maxX && r.maxX > origin.minX
    }
    func rank(_ i: Int) -> (CGFloat, CGFloat, Int) {
      let r = candidates[i].1
      return (along(r), horizontal ? abs(r.midY - origin.midY) : abs(r.midX - origin.midX), i)
    }
    return candidates.indices
      .filter {
        let r = candidates[$0].1
        return along(r) > 0 && beyond(r) && overlaps(r)
      }
      .min { rank($0) < rank($1) }
      .map { candidates[$0].0 }
  }

  private static func neighbor(
    of window: WindowID, toward heading: Heading, _ model: SpaceModel, _ context: ActionContext,
    skipping skipped: Set<WindowID> = []
  ) -> WindowID? {
    guard let members = model.space(model.focusedSpace).map({ Set($0.windows) }) else {
      return nil
    }
    let frames = context.frames.filter { members.contains($0.window) }
    guard let origin = frames.first(where: { $0.window == window })?.frame else { return nil }
    return nearest(
      from: origin, toward: heading,
      among: frames.filter { $0.window != window && !skipped.contains($0.window) }
        .map { ($0.window, $0.frame) })
  }

  private static func display(
    toward heading: Heading, _ model: SpaceModel, _ context: ActionContext
  )
    -> SpaceID?
  {
    guard let origin = context.displays[model.focusedSpace] else { return nil }
    let others = model.spaceOrder.compactMap { id in
      context.displays[id].flatMap { id == model.focusedSpace ? nil : (id, $0) }
    }
    return nearest(from: origin, toward: heading, among: others)
  }

  private static func send(
    _ window: WindowID?, to target: SpaceID, follow: Bool, _ model: inout SpaceModel
  ) -> ActionStep {
    guard let window, let from = model.spaceID(containing: window), from != target,
      model.space(target) != nil, let position = model.space(from)?.windows.firstIndex(of: window),
      model.move(window, to: target)
    else { return .none }
    return .send(window, from: from, at: position, to: target, follow: follow)
  }

  private static func moveGroup(_ window: WindowID, to target: SpaceID, _ model: inout SpaceModel)
    -> ActionStep
  {
    guard let from = model.spaceID(containing: window), let space = model.space(from),
      let group = space.stackGroup(containing: window),
      let position = space.windows.firstIndex(of: group.members[0]),
      model.moveGroup(containing: window, to: target)
    else { return .none }
    return .send(group.active, from: from, at: position, to: target, follow: false)
  }
}
