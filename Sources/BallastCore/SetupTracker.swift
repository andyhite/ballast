/// Where every Space goes under one recognized display setup.
public struct ScreenArrangement: Equatable, Sendable {
  public let placement: DisplayPlacement
  public let resolution: SpaceResolution

  /// The display handle that shows `space`, or nil when the Space is not mapped.
  public func display(of space: SpaceID) -> UInt32? {
    resolution.spaces[space].flatMap { placement.displays[$0.role] }
  }
}

/// A temporary display edit. Exchanges stay together, including across successive exchanges.
public struct DisplayMove: Equatable, Sendable {
  public let setup: DisplaySetup
  public let roles: [SpaceID: ScreenRole]

  /// Validate both sides before editing, including when replayed over a newer file.
  public func apply(to configuration: inout Configuration) throws(Configuration.AssignmentError) {
    let saved = configuration.resolution(for: setup).spaces
    for id in roles.keys {
      guard let space = saved[id] else { throw .spaceRemoved }
      guard !space.isFallback else { throw .noDisplay }
    }
    for (id, role) in roles {
      try configuration.assign(\.role, role, to: id, in: setup)
    }
  }
}

/// Follows display snapshots and re-resolves Spaces when the setup changes. It reads the Space
/// model and saved mappings and never changes either. A window's display always derives from
/// its current Space, so no earlier placement is replayed.
public struct SetupTracker: Equatable, Sendable {
  public private(set) var current: ScreenArrangement?
  /// The Space each display shows now: the arrangement's choice, then every `show` since.
  public private(set) var visible: [ScreenRole: SpaceID] = [:]
  public private(set) var moves: [DisplayMove] = []
  private var baseline: [SpaceID: ResolvedSpace] = [:]
  private var inactiveVisible: [DisplaySetup: [ScreenRole: SpaceID]] = [:]

  public init() {}

  /// A settings edit can remove Spaces while placement is paused or displays are settling.
  package mutating func forgetRemovedSpaces(in order: [SpaceID]) {
    guard let current, current.resolution.order != order else { return }
    let live = Set(order)
    visible = visible.filter { live.contains($0.value) }
    for setup in inactiveVisible.keys {
      inactiveVisible[setup] = inactiveVisible[setup]?.filter { live.contains($0.value) }
    }
  }

  /// Returns true when the arrangement changed. A snapshot with no active display (a lid
  /// closing before the external reports) keeps the current arrangement, and a repeat of the
  /// same snapshot changes nothing, including which Space each display shows.
  @discardableResult
  public mutating func displaysChanged(
    _ displays: [DisplayDescriptor], model: SpaceModel, saved: [DisplaySetup: SetupMapping]
  ) -> Bool {
    let order = model.spaceOrder
    forgetRemovedSpaces(in: order)
    guard case .recognized(let placement) = SetupRecognizer.recognize(displays) else {
      return false
    }
    if let previous = current?.placement.setup, previous != placement.setup {
      inactiveVisible[previous] = visible
      visible = inactiveVisible.removeValue(forKey: placement.setup) ?? [:]
      moves.removeAll()
    }
    let savedSpaces = SpaceMapper.resolve(
      setup: placement.setup, spaceOrder: order, focused: model.focusedSpace,
      saved: saved[placement.setup], priorVisible: visible)
    baseline = savedSpaces.spaces
    let resolution = moves.isEmpty ? savedSpaces : resolve(placement.setup, model, visible)
    guard
      placement != current?.placement || resolution.spaces != current?.resolution.spaces
        || resolution.order != current?.resolution.order
        || visible.count != resolution.visible.count
    else { return false }
    current = ScreenArrangement(placement: placement, resolution: resolution)
    visible = resolution.visible
    return true
  }

  mutating func discardMoves(model: SpaceModel) {
    guard !moves.isEmpty, let placement = current?.placement else { return }
    moves.removeAll()
    let resolution = resolve(placement.setup, model, visible)
    current = ScreenArrangement(placement: placement, resolution: resolution)
    visible = resolution.visible
  }

  /// Propose the new assignment and both visible Spaces before touching the desktop.
  mutating func moveFocused(_ model: SpaceModel, toDisplayOf target: SpaceID) -> Bool {
    let id = model.focusedSpace
    guard let arrangement = current,
      let source = arrangement.resolution.spaces[id]?.role, visible[source] == id,
      let destination = arrangement.resolution.spaces[target]?.role, visible[destination] == target,
      source != destination
    else { return false }
    let local = arrangement.resolution.spaces(on: source)
    guard let index = local.firstIndex(of: id) else { return false }
    var roles = [id: destination]
    if local.count == 1 {
      roles[target] = source
      visible[source] = target
    } else {
      visible[source] = local[index + 1 < local.count ? index + 1 : index - 1]
    }
    visible[destination] = id
    moves.removeAll { move in
      guard move.roles.keys.contains(where: { roles[$0] != nil }) else { return false }
      roles.merge(move.roles) { latest, _ in latest }
      return true
    }
    let setup = arrangement.placement.setup
    moves.append(DisplayMove(setup: setup, roles: roles))
    let resolution = resolve(setup, model, visible)
    current = ScreenArrangement(placement: arrangement.placement, resolution: resolution)
    return true
  }

  /// A saved role, a move back home or a removed Space no longer needs an override.
  private mutating func resolve(
    _ setup: DisplaySetup, _ model: SpaceModel, _ prior: [ScreenRole: SpaceID]
  ) -> SpaceResolution {
    var spaces = baseline
    moves = moves.compactMap { move in
      let roles = move.roles.filter { id, role in
        guard let space = baseline[id], space.role != role else { return false }
        spaces[id] = ResolvedSpace(role: role, layout: space.layout, isFallback: space.isFallback)
        return true
      }
      return roles.isEmpty ? nil : DisplayMove(setup: setup, roles: roles)
    }
    return SpaceMapper.resolution(
      spaces: spaces, roles: setup.roles, spaceOrder: model.spaceOrder, focused: model.focusedSpace,
      priorVisible: prior)
  }

  /// Shows `space` on the display it is assigned to. False without an arrangement or for a
  /// Space the arrangement does not know.
  @discardableResult
  public mutating func show(_ space: SpaceID) -> Bool {
    guard let role = current?.resolution.spaces[space]?.role else { return false }
    visible[role] = space
    return true
  }
}

/// What one placement pass does under an arrangement: the screen and layout each shown Space
/// fills, the windows of Spaces no display shows (to hide) and the hidden windows of shown
/// Spaces (to show). Built fresh for every pass, so nothing from an earlier setup is replayed.
public struct PlacementPlan: Equatable, Sendable {
  public struct Target: Equatable, Sendable {
    public let space: SpaceID
    public let screen: ScreenArea
    public let layout: LayoutName
  }

  /// Shown Spaces in Space order, one per display.
  public let targets: [Target]
  public let conceal: [WindowID]
  public let reveal: [WindowID]

  /// Nil when a display the arrangement uses has no screen: the screens have not caught up
  /// with the displays (or there are none), so nothing may be written yet. `uncertain`
  /// windows are recorded but not proven hidden, so they are hidden again.
  public init?(
    model: SpaceModel, arrangement: ScreenArrangement, visible: [ScreenRole: SpaceID],
    screens: [ScreenArea], concealed: Set<WindowID>, uncertain: Set<WindowID> = []
  ) {
    let shown = Set(visible.values)
    var targets: [Target] = []
    for space in model.spaces where shown.contains(space.id) {
      guard let resolved = arrangement.resolution.spaces[space.id],
        let display = arrangement.placement.displays[resolved.role],
        let screen = screens.first(where: { $0.id == display })
      else { return nil }
      targets.append(Target(space: space.id, screen: screen, layout: resolved.layout))
    }
    guard !targets.isEmpty else { return nil }
    self.targets = targets
    // Attached windows follow their Space's visibility but are never laid out.
    conceal = model.spaces.filter { !shown.contains($0.id) }.flatMap { $0.windows + $0.attached }
      .filter { !concealed.contains($0) || uncertain.contains($0) }
    reveal = model.spaces.filter { shown.contains($0.id) }.flatMap { $0.windows + $0.attached }
      .filter(concealed.contains)
  }
}

/// A reconcile read can race a real notification while waiting for the main thread.
package struct DisplaySnapshot: Equatable, Sendable {
  package let displays: [DisplayDescriptor]
  package let screens: [ScreenArea]

  package init(displays: [DisplayDescriptor], screens: [ScreenArea]) {
    self.displays = displays
    self.screens = screens
  }

  package func replaces(_ previous: Self, epoch: DisplayEpoch, since start: UInt64) -> Bool {
    self != previous && !epoch.stale(since: start)
  }
}

/// One burst can span sleep and several snapshots without a usable screen. Even a nil
/// focus is a sample; never replace it with the focus macOS picked during the change.
package struct PlacementChange {
  private var recorded = false
  private var before: WindowID?
  private var changed = false

  package init() {}

  package mutating func noteFocus(_ window: @autoclosure () -> WindowID?) {
    guard !recorded else { return }
    before = window()
    recorded = true
  }

  package mutating func take(changed: Bool, plan: PlacementPlan?) -> (
    plan: PlacementPlan, changed: Bool, before: WindowID?
  )? {
    // The tracker may already recognize the new setup before NSScreen catches up.
    self.changed = self.changed || changed
    guard let plan else { return nil }
    return (plan, self.changed, before)
  }

  package mutating func complete(stale: Bool) {
    if !stale { self = PlacementChange() }
  }

  package enum Retry { case snapshot, placement, none }

  package func retry(arrangement: ScreenArrangement?, plan: PlacementPlan?) -> Retry {
    guard arrangement != nil else { return .none }
    guard plan != nil else { return .snapshot }
    return changed || recorded ? .placement : .none
  }
}

/// Which window gets focus back after a display change, if any.
public enum FocusRestore {
  /// Attached windows follow a Space's visibility but own their focus like untracked windows.
  package static func allowsRaise(_ now: WindowID?, model: SpaceModel) -> Bool {
    guard let now else { return true }
    return model.memberSpaceID(containing: now) != nil
  }

  /// - Parameters:
  ///   - before: the window focused when the change began.
  ///   - now: the window focused after the change settled.
  ///   - target: the focused Space's focus target.
  ///   - onScreen: windows of shown Spaces that are not hidden.
  ///   - model: distinguishes managed but hidden windows from other apps' panels and dialogs.
  /// - Returns: `target` only if focus moved to nothing or to a hidden managed window.
  public static func window(
    before: WindowID?, now: WindowID?, target: WindowID?, onScreen: Set<WindowID>, model: SpaceModel
  ) -> WindowID? {
    guard let target, now != target, now != before, allowsRaise(now, model: model) else {
      return nil
    }
    if let now, onScreen.contains(now) { return nil }
    return target
  }
}
