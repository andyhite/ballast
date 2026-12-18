import CoreGraphics

/// What a Space transition drives around the model: the window client, the durable recovery
/// state and app activation. WindowObserver supplies the Accessibility ones on its worker
/// thread; tests supply deterministic ones. An implementation never reads or writes the
/// `SpaceSession` the transition runs on.
public protocol SpaceDesktop {
  associatedtype Client: ConcealClient
  var client: Client { get }
  var screens: [ScreenArea] { get }
  /// What an earlier session left that no live window matched yet; every save carries it,
  /// each unmatched window in its saved slot.
  var carried: Recovery { get }
  /// Names a window across sessions; nil when it cannot be named.
  func key(_ window: WindowID) -> WindowKey?
  /// Tile to physical host in the last successful snapshot, never authority to move a window.
  var savedKeys: [WindowID: WindowKey] { get nonmutating set }
  func missingRecoveryKey(_ window: WindowID)
  /// Nameable and not still owned by an earlier session's recovery.
  func canRecordHide(_ window: WindowID) -> Bool
  /// False for a known exclusion; a failed read proves neither presence nor absence.
  func desktopPlacement(_ window: WindowID) -> Result<Bool, FrameError>
  func isAppHidden(_ pid: Int32) -> Bool
  /// The observer knows temporary choices even before the first pass on a new display.
  var workingLayouts: WorkingLayouts? { get }
  /// Where a window is animating to, if it is.
  func destination(of window: WindowID) -> CGRect?
  /// Writes the recovery state. False when it was not written.
  func persist(_ state: RecoveryState) -> Bool
  /// After the pending save, before the first move. `before` are the outgoing windows'
  /// frames, `after` the incoming ones' restore frames. False stops the switch (the displays
  /// changed): nothing has moved.
  func willMove(
    hiding outgoing: [WindowID], showing incoming: [WindowID], from before: [WindowFrame],
    to after: [WindowFrame]
  ) -> Bool
  /// A move that `willMove` let start failed and was rolled back.
  func moveFailed()
  /// Raises the exact window and activates its app. False if either refused.
  @discardableResult func activate(_ window: WindowID) -> Bool
  /// Take focus only from a newly parked window. Return that window if activation failed.
  func releaseFocus(from parked: [WindowID]) -> WindowID?
}

extension SpaceDesktop {
  public var workingLayouts: WorkingLayouts? { nil }

  func recoveryKey(_ window: WindowID) -> WindowKey? {
    let host = key(window)
    if host == nil { missingRecoveryKey(window) }
    return host
  }

  func isConcealable(_ window: WindowID) -> Bool {
    canRecordHide(window) && desktopPlacement(window) == .success(true)
  }

  /// A verified park still belongs to recovery until its scheduled takeover.
  package func hasCarriedPark(_ window: WindowID) -> Bool {
    guard !carried.leftover.hidden.isEmpty, let key = key(window) else { return false }
    return carried.leftover.hidden.contains { $0.window == key && $0.parked != nil }
  }

  /// Recovery owns the original until takeover. Don't probe the window again during
  /// backoff or count a window excluded for that reason as already parked.
  func deferredHide(where required: (WindowID) -> Bool) -> TransitionRefusal? {
    for record in carried.leftover.hidden where record.parked == nil {
      let id = carried.owner(of: record.window)
      guard required(id), key(id) == record.window, desktopPlacement(id) != .success(false)
      else { continue }
      return .failed(
        SwitchFailure(window: id, step: .conceal, error: .awaitingRecovery, stranded: [id]))
    }
    return nil
  }

  func deferredHide(in plan: PlacementPlan, rollback: ActionRollback) -> TransitionRefusal? {
    deferredHide { id in
      guard plan.conceal.contains(id), !rollback.model.isAttached(id) else { return false }
      // Switching one display need not wait for a different, already inactive Space.
      guard let old = rollback.model.spaceID(containing: id) else { return false }
      return rollback.visible.values.contains(old)
    }
  }
}

/// Why a transition did not commit. The model and shown Spaces are as they were before it.
public enum TransitionRefusal: Error, Equatable, Sendable {
  /// Displays are settling.
  case settling
  /// No display shows the target Space in this setup.
  case noDisplay
  /// A display the arrangement uses has no screen yet.
  case noScreens
  /// A window could not be read, its restore frame could not be saved, or the displays
  /// changed before the first move. Nothing moved.
  case notPrepared
  /// The desktop refused; the switch was rolled back except `stranded` windows.
  case failed(SwitchFailure)
  /// A provisional placement was invalidated. Any window that refused rollback is listed.
  case cancelled(stranded: [WindowID])
  /// Not every window required to hide did so. The move was rolled back.
  case incompleteHide(stranded: [WindowID])
  /// The final recovery write failed. Any window that refused rollback is listed.
  case notSaved(stranded: [WindowID])
}

public typealias TransitionResult = Result<SwitchReport, TransitionRefusal>

/// Focus landing on a window outside Ballast (Cmd-Tab, Dock, Mission Control).
public enum ExternalFocus: Equatable, Sendable {
  /// Not a tracked window: nothing changed.
  case ignored
  /// The window's Space is shown; only focus history changed.
  case focused
  /// Provisional selection. Finish with a focused layout pass, not a general Space reveal.
  case layout
  /// Its Space was hidden: the switch that showed it, or why it stayed.
  case switched(TransitionResult)
}

/// The state Space transitions change together: membership and focus (the model), the Space
/// each display shows, Ballast's hides and the shown windows the layout had no room for.
/// Its owner holds one; every switch, focus-driven switch and send commits or rolls back
/// all of it here.
public struct SpaceSession: Sendable {
  public var model: SpaceModel
  public var setup = SetupTracker()
  public var concealer = Concealer()
  /// Shown-Space windows the layout had no room for, hidden until they fit again.
  public var overflowed: Set<WindowID> = []
  /// Sizing and viewport belong to a Space on one screen role. Only a successful pass replaces
  /// the frames used for navigation, miniatures and minimize notifications.
  public var layoutStates: [LayoutKey: SpaceLayoutState] = [:]
  public var placedFrames: [SpaceID: [WindowFrame]] = [:]
  public internal(set) var anchors: [WindowID: WindowAnchor] = [:]
  var anchorAreas: [SpaceID: AnchorArea] = [:]
  public var reflows = MinimizeReflow()
  public internal(set) var followsFocus: Set<SpaceID> = []
  public internal(set) var comparison = CompareSession()
  /// Compare owes the tile a return even when another tab now owns its physical key.
  struct BorrowedPane: Sendable {
    var tile: WindowID
    var record: RecoveryRecord
    var placed: CGRect?
    var failures = 0
    var retryAt = 0.0
  }
  var borrowed: [BorrowedPane] = []

  public init(model: SpaceModel) { self.model = model }

  package func layoutState(for space: SpaceID) -> SpaceLayoutState? {
    guard let role = setup.current?.resolution.spaces[space]?.role else { return nil }
    return layoutStates[LayoutKey(space: space, role: role)]
  }

  package func layoutState(for space: SpaceID, resolved: ResolvedSpace, config: Configuration)
    -> SpaceLayoutState
  {
    if let state = layoutStates[LayoutKey(space: space, role: resolved.role)] { return state }
    var state = SpaceLayoutState()
    state.applyPreferences(config.layouts, replacing: LayoutPreferences())
    return state
  }

  package mutating func reconcile(
    with config: Configuration, destinations: [SpaceID: SpaceID], recovery: inout Recovery,
    key: (WindowID) -> WindowKey?
  ) {
    let removed = recovery.reconcile(&model, with: config, destinations: destinations, key: key)
    guard !removed.isEmpty else { return }
    for key in layoutStates.keys where removed[key.space] != nil { layoutStates[key] = nil }
    for space in removed.keys {
      placedFrames[space] = nil
      anchorAreas[space] = nil
      followsFocus.remove(space)
      reflows.forget(space)
    }
  }

  public mutating func resetLayoutOverrides(preferences: LayoutPreferences) {
    setup.discardMoves(model: model)
    for key in layoutStates.keys {
      layoutStates[key]?.reset(preferences: preferences)
    }
    followsFocus.removeAll()
  }

  /// Apply only changes in identity. A resume can collect deltas for many apps before
  /// touching the desktop. A switch may have skipped a temporarily unlisted window.
  @discardableResult
  public mutating func apply(
    _ delta: WindowDelta, decisions: [WindowID: Adoption], fixed: Set<WindowID>,
    attachedSpaces: [WindowID: SpaceID] = [:], recovery: inout Recovery,
    key: (WindowID) -> WindowKey?
  ) -> Bool {
    var placed = false
    recovery.resolveJoins(delta, concealer: concealer, key: key)
    // A detached window can inherit the group's offscreen frame, but not proof of parking.
    for (id, source) in delta.detached where concealer.concealed[id] == nil {
      let host = key(id)
      if let record = concealer.concealed[source], !recovery.hasPendingHide(host) {
        concealer.insert(id, Concealment(method: .unverified, restore: record.restore))
      } else if let host {
        recovery.inheritHide(id, key: host, from: source)
      }
    }
    for id in delta.added {
      let host = key(id)
      let anchor = host.flatMap(recovery.pendingAnchor)
      var decision = decisions[id]
      if id == delta.firstTab, case .place(_, let floating) = decision,
        let source = delta.detached[id], model.spaceID(containing: source) != nil
      {
        decision = .place(space: nil, floating: floating)
      }
      if recovery.adopt(
        id, key: host, as: decision, resizable: !fixed.contains(id),
        after: delta.detached[id], attachedSpace: attachedSpaces[id], in: &model)
      {
        if let anchor { anchors[id] = anchor }
        placed = true
      }
    }
    for id in delta.removed {
      // Late tab evidence retires the tile, not the host that still owes a return.
      if let owner = delta.joined[id] {
        model.followJoin(id, to: owner)
        let host = key(owner)
        if concealer.concealed[owner] == nil, !recovery.hasPendingHide(host),
          let record = concealer.concealed[id]
        {
          concealer.insert(owner, record)
          placed = true
        }
        if !isComparing(owner), let index = borrowed.firstIndex(where: { $0.tile == id }) {
          borrowed[index].tile = owner
        }
      }
      remove(id)
      recovery.retire(id)
    }
    for id in delta.replaced {
      model.detachFromGroup(id)
      forgetPlacement(id)
      recovery.retire(id)
    }
    return placed || !delta.replaced.isEmpty || delta.relisted
  }

  /// Resolve the actual displays before the first resumed placement. A window the user
  /// focused while paused may belong to a Space that wasn't visible on the old setup.
  /// Returns windows that refused to park again, or nil until screens match the displays.
  public mutating func resume(
    focused: WindowID?, displays: [DisplayDescriptor], saved: [DisplaySetup: SetupMapping],
    desktop: some SpaceDesktop
  ) -> [WindowID]? {
    // Keep overflow parked until layout runs, but discard pre-pause layout membership.
    reflows = MinimizeReflow()
    if let focused { model.focus(focused) }
    setup.displaysChanged(displays, model: model, saved: saved)
    setup.show(model.focusedSpace)
    guard case .recognized = SetupRecognizer.recognize(displays),
      let plan = plan(screens: desktop.screens)
    else { return nil }

    // A failed pause restore can leave a parking spot inside a newly attached display.
    // The placement plan skips recorded hides, except those it is about to reveal.
    let revealing = Set(plan.reveal)
    var failed: [WindowID] = []
    for id in concealer.concealed.keys {
      guard overflowed.contains(id) || !revealing.contains(id) || isInactiveMember(id, desktop),
        desktop.isConcealable(id)
      else { continue }
      if case .failure = concealer.repark(
        id, screens: desktop.screens, client: desktop.client)
      {
        failed.append(id)
      }
    }
    return failed.sorted { ($0.pid, $0.number) < ($1.pid, $1.number) }
  }

  public func isShown(_ space: SpaceID?) -> Bool {
    space.map { setup.visible.values.contains($0) } ?? false
  }

  /// The shown Spaces a committed switch left to arrange: those it selected or moved a window
  /// between, any a display newly shows and any whose member it hid or showed. Every other
  /// display keeps its arrangement, so its windows' owners are not asked again.
  package func shownSpaces(
    affectedBy report: SwitchReport, selecting spaces: [SpaceID],
    since before: [ScreenRole: SpaceID]
  ) -> Set<SpaceID> {
    var affected = Set(spaces)
    for (role, space) in setup.visible where before[role] != space { affected.insert(space) }
    for id in report.concealed + report.revealed {
      if let space = model.memberSpaceID(containing: id) { affected.insert(space) }
    }
    return affected.filter(isShown)
  }

  private func layout(of space: SpaceID, on desktop: some SpaceDesktop) -> LayoutName {
    guard let resolved = setup.current?.resolution.spaces[space] else { return .stack }
    if let working = desktop.workingLayouts {
      return working.layout(of: space, resolved: resolved)
    }
    return layoutStates[LayoutKey(space: space, role: resolved.role)]?.layout ?? resolved.layout
  }

  package func isInactiveMember(
    _ window: WindowID, _ desktop: some SpaceDesktop, in previous: SpaceModel? = nil
  ) -> Bool {
    let model = previous ?? self.model
    guard let space = model.spaceID(containing: window),
      let group = model.space(space)?.stackGroup(containing: window)
    else { return false }
    return group.active != window && layout(of: space, on: desktop) != .floating
  }

  /// Windows of hidden Spaces to hide include uncertain ones: a record is not proof.
  public func plan(screens: [ScreenArea]) -> PlacementPlan? {
    setup.current.flatMap {
      PlacementPlan(
        model: model, arrangement: $0, visible: setup.visible, screens: screens,
        concealed: Set(concealer.concealed.keys), uncertain: concealer.uncertain)
    }
  }

  /// Keep off-desktop windows pending: leaving fullscreen need not change the AX listing.
  public mutating func retryRecovery(
    _ recovery: inout Recovery, now: Double, force: Bool = false, settling: Bool,
    desktop: some SpaceDesktop
  ) -> Bool {
    guard !settling, !desktop.screens.isEmpty else { return false }
    let taken = recovery.retry(
      listed: { key, tile in desktop.key(tile) == key },
      canPlace: { desktop.desktopPlacement($0) == .success(true) },
      now: now, force: force, concealer: &concealer,
      screens: desktop.screens, client: desktop.client)
    for (id, hidden) in taken
    where hidden && isShown(model.spaceID(containing: id)) && !isInactiveMember(id, desktop)
      && isRevealable(id, desktop: desktop)
    {
      // Repair a pending move on a shown Space before placement can replace its original frame.
      let pending = concealer.concealed[id]?.method == .unverified
      _ = concealer.reveal(
        id, at: nil, exact: pending, screens: desktop.screens, client: desktop.client)
    }
    return !taken.isEmpty
  }

  /// An unreadable minimize state blocks a move, but isn't evidence of a user hide.
  func minimizedByUser(_ window: WindowID, desktop: some SpaceDesktop) -> Bool? {
    guard case .success(let minimized) = desktop.client.isMinimized(window) else { return nil }
    return minimized
  }

  public func isRevealable(_ window: WindowID, desktop: some SpaceDesktop) -> Bool {
    desktop.desktopPlacement(window) == .success(true)
      && minimizedByUser(window, desktop: desktop) == false
  }

  /// A window pick requires that exact member. Space navigation can skip an excluded last focus.
  package func layoutFocus(
    for target: SpaceID, action: WindowAction, desktop: some SpaceDesktop
  ) -> WindowID? {
    guard let space = model.space(target), let id = space.lastFocus,
      overflowed.contains(id) || space.stackGroup(containing: id) != nil
    else { return nil }
    switch action {
    case .focusWindow, .focusLast: return id
    default: return isRevealable(id, desktop: desktop) ? id : nil
    }
  }

  /// Only a committed arrangement can confirm a parked window is intentional overflow.
  public func stranded(desktop: some SpaceDesktop) -> [WindowID] {
    concealer.concealed.keys.filter { window in
      guard let space = model.spaceID(containing: window), isShown(space) else { return false }
      if isInactiveMember(window, desktop), concealer.concealed[window]?.method != .unverified {
        return false
      }
      if overflowed.contains(window), reflows.included(window, in: space) { return false }
      return !desktop.isAppHidden(window.pid) && minimizedByUser(window, desktop: desktop) != true
    }
  }

  /// Writes the session's recovery state. `pending` windows are about to move, with their
  /// restore frames; while they move the file keeps `committed`'s model, so a crash
  /// mid-transition comes back to the state before it. A missing live key can carry an
  /// existing hide forward, but cannot authorize a pending move or a new anchor.
  @discardableResult
  public func save(
    pending: [WindowID: CGRect] = [:], committed: ActionRollback? = nil,
    to desktop: some SpaceDesktop
  ) -> Bool {
    let model = committed?.model ?? self.model
    let anchors = committed?.anchors ?? self.anchors
    var keys: [WindowID: WindowKey] = [:]
    var missing: Set<WindowID> = []
    var complete = true
    var state = RecoveryState(
      model: model, shown: model.focusedSpace, concealer: concealer, pending: pending,
      anchors: anchors, carried: desktop.carried
    ) { id in
      if let key = keys[id] { return key }
      if missing.contains(id) { return nil }
      if let key = desktop.recoveryKey(id) {
        keys[id] = key
        return key
      }
      missing.insert(id)
      let hidden = concealer.concealed[id] != nil
      guard pending[id] == nil, hidden || anchors[id] == nil else {
        complete = false
        return nil
      }
      // A tab's host number can differ from its tile. Keep the original restore frame
      // under that host, and retain membership even when this pass reveals the window.
      let saved = desktop.savedKeys[id]
      if hidden && saved == nil { complete = false }
      keys[id] = saved
      return saved
    }
    // A live tab may have claimed a missing tile's old host. Never write two owners.
    guard complete, missing.isEmpty || Set(keys.values).count == keys.count else { return false }
    for pane in borrowed {
      guard let record = pane.record.retargeted(to: desktop.recoveryKey(pane.tile)) else {
        return false
      }
      state.hidden.removeAll { $0.window == record.window }
      state.hidden.append(record)
    }
    guard desktop.persist(state) else { return false }
    desktop.savedKeys = keys
    return true
  }

  enum HideEligibility {
    case eligible, excluded, missingKey
    case failed(FrameError)
  }

  /// A missing key is not a desktop exclusion: the window may still be visible.
  func hideEligibility(_ id: WindowID, desktop: some SpaceDesktop) -> HideEligibility {
    let recordable = desktop.canRecordHide(id)
    guard recordable || desktop.recoveryKey(id) == nil else { return .excluded }
    switch desktop.desktopPlacement(id) {
    case .success(false): return .excluded
    case .success(true): return recordable ? .eligible : .missingKey
    case .failure(let error):
      // A failed read may defer a new placement, but cannot clear a pending hide.
      guard concealer.concealed[id]?.method == .unverified,
        minimizedByUser(id, desktop: desktop) != true
      else { return .excluded }
      return .failed(error)
    }
  }

  /// Hides eligible candidates and shows `incoming`, all or nothing. The restore frames are saved
  /// before anything moves; without that record nothing moves, and a window minimized while
  /// this was prepared (so with no record) refuses the switch if it is restored meanwhile.
  /// `targets` are tiles to show incoming windows at directly. Nil when nothing moved
  /// because it could not start.
  public mutating func switchWindows(
    hiding candidates: [WindowID], showing incoming: [WindowID],
    targets: [WindowID: CGRect] = [:], relocating: [WindowFrame] = [],
    exact: (WindowID) -> Bool = { _ in false }, committed: ActionRollback? = nil,
    desktop: some SpaceDesktop, isCurrent: () -> Bool = { true }
  ) -> SwitchReport? {
    var outgoing: [WindowID] = []
    for id in candidates {
      // A failed read of the outgoing member is not proof that its owner hid it.
      if isInactiveMember(id, desktop), isShown(model.spaceID(containing: id)) {
        if desktop.hasCarriedPark(id) { continue }
        switch desktop.desktopPlacement(id) {
        case .success(false): continue
        case .success(true):
          guard desktop.canRecordHide(id) else {
            if desktop.key(id) == nil { desktop.missingRecoveryKey(id) }
            return nil
          }
          outgoing.append(id)
          continue
        case .failure: return nil
        }
      }
      switch hideEligibility(id, desktop: desktop) {
      case .eligible: outgoing.append(id)
      case .excluded: continue
      case .missingKey where concealer.concealed[id] == nil:
        // The pending save refuses a new hide; a user minimize still needs rechecking.
        outgoing.append(id)
      case .missingKey:
        guard minimizedByUser(id, desktop: desktop) == true else { return nil }
      case .failed(let error):
        var report = SwitchReport()
        report.failure = SwitchFailure(
          window: id, step: .conceal, error: .frame(error), stranded: [id])
        return report
      }
    }
    guard !outgoing.isEmpty || !incoming.isEmpty || !relocating.isEmpty else {
      return SwitchReport()
    }
    let client = desktop.client
    var originals: [WindowID: CGRect] = [:]
    var interrupted: [WindowID: CGRect] = [:]
    var minimized: Set<WindowID> = []
    var before: [WindowFrame] = []
    // A retry that restores committed visibility isn't a change to undo on refusal.
    let previous = committed ?? ActionRollback(model: model, setup: setup)
    func shownSpace(_ id: WindowID) -> SpaceID? {
      guard let space = previous.model.spaceID(containing: id), !overflowed.contains(id),
        previous.visible.values.contains(space), !isInactiveMember(id, desktop, in: previous.model)
      else { return nil }
      return space
    }
    var repairs: Set<WindowID> = []
    for id in outgoing {
      if concealer.concealed[id] != nil {
        if shownSpace(id) == nil { repairs.insert(id) }
        continue
      }
      guard case .success(let isMinimized) = client.isMinimized(id) else { return nil }
      if isMinimized {
        minimized.insert(id)
        continue
      }
      guard case .success(let frame) = client.frame(of: id) else { return nil }
      let restore = desktop.destination(of: id) ?? frame
      if restore != frame { interrupted[id] = frame }
      originals[id] = restore
      before.append(WindowFrame(id, frame))
    }
    // Even a visible relocation can strand a window offscreen before rollback or a crash.
    for old in relocating { originals[old.window] = old.frame }
    guard originals.isEmpty || save(pending: originals, committed: committed, to: desktop)
    else { return nil }
    var targets = targets
    let after = incoming.compactMap { id -> WindowFrame? in
      guard let record = concealer.concealed[id] else { return nil }
      if let space = shownSpace(id) {
        repairs.insert(id)
        // A retry can finish restoring a Scrolling strip without a new layout pass.
        // Only trust the committed tile while it still shows on its own display.
        if targets[id] == nil, model.spaceID(containing: id) == space,
          let role = setup.current?.resolution.spaces[space]?.role,
          let display = setup.current?.placement.displays[role],
          layoutStates[LayoutKey(space: space, role: role)]?.layout == .scrolling,
          let tile = placedFrames[space]?.first(where: { $0.window == id }),
          FrameApplier.same(tile.frame.integral, record.restore),
          let screen = desktop.screens.first(where: { $0.id == display }),
          screen.visible.intersects(tile.frame),
          !Concealer.isParked(record.restore, on: desktop.screens)
        {
          targets[id] = record.restore
        }
      }
      return WindowFrame(id, record.restore)
    }
    // A user minimize skipped above has no pending record, even if it ends mid-switch.
    let hiding = before.count == outgoing.count ? outgoing : before.map(\.window)
    guard isCurrent(), desktop.willMove(hiding: hiding, showing: incoming, from: before, to: after)
    else { return nil }
    var result = concealer.switchSpaces(
      conceal: outgoing, reveal: incoming, screens: desktop.screens, client: client,
      restoreFrames: originals, targets: targets, relocating: relocating, exact: exact,
      unprepared: minimized, repairs: repairs, isCurrent: isCurrent)
    if result.failure != nil { desktop.moveFailed() }
    result.interrupted = interrupted
    return result
  }

  /// Hides the windows of Spaces no display shows and shows the shown Spaces' hidden ones,
  /// all or nothing, then saves. On failure the model and shown Spaces go back as `rollback`
  /// holds them (when given) and that is saved.
  public mutating func showShown(
    rollback: ActionRollback? = nil, desktop: some SpaceDesktop, isCurrent: () -> Bool = { true }
  ) -> TransitionResult {
    guard let plan = plan(screens: desktop.screens) else {
      return refuse(.noScreens, rollback, desktop)
    }
    if let rollback, let failure = desktop.deferredHide(in: plan, rollback: rollback) {
      return refuse(failure, rollback, desktop)
    }
    var outgoing = plan.conceal.filter { !isComparing($0) && !model.isAttached($0) }
    for target in plan.targets {
      guard let space = model.space(target.space), !space.stackGroups.isEmpty else { continue }
      for id in space.inactiveMembers(in: layout(of: space.id, on: desktop))
      where !isComparing(id) && concealer.needsHide(id) {
        outgoing.append(id)
      }
    }
    var incoming: [WindowID] = []
    for id in plan.reveal where !isComparing(id) && !model.isAttached(id) {
      guard !isInactiveMember(id, desktop) else { continue }
      if overflowed.contains(id) {
        if concealer.concealed[id]?.method == .unverified { outgoing.append(id) }
      } else if isRevealable(id, desktop: desktop) {
        incoming.append(id)
      }
    }
    // A rule can exclude the surviving route. Return its window without adopting it.
    for id in concealer.concealed.keys
    where model.spaceID(containing: id) == nil && !isComparing(id)
      && isRevealable(id, desktop: desktop)
    {
      incoming.append(id)
    }
    guard
      var result = switchWindows(
        hiding: outgoing, showing: incoming, committed: rollback, desktop: desktop,
        isCurrent: isCurrent)
    else { return refuse(.notPrepared, rollback, desktop) }
    if let failure = result.failure { return refuse(.failed(failure), rollback, desktop) }
    // Only verified attached parks participate in focus release and rollback.
    if isCurrent() {
      syncAttached(desktop: desktop) { id in
        result.attachedParks.append(id)
        // A repair on a Space that was already hidden must survive rollback.
        if let rollback, let space = rollback.model.spaceID(containing: id),
          !rollback.visible.values.contains(space)
        {
          result.repairs.insert(id)
        }
      }
    }
    // Eligibility and persistence can both outlive consent, even with no visibility writes.
    if isCurrent(), !save(to: desktop) {
      return undoMove(result, rollback, desktop)
    }
    guard isCurrent() else {
      let stranded = concealer.undo(result, desktop.screens, desktop.client, relocating: [])
      desktop.moveFailed()
      return refuse(.cancelled(stranded: stranded), rollback, desktop)
    }
    // A hidden Space may have gained windows or new gaps since its last layout.
    overflowed.subtract(result.revealed)
    return .success(result)
  }

  /// Shows `target` on its display and focuses it, concealing what it replaces there. On
  /// failure every display shows what it showed before and the model is as `rollback`
  /// (default: as it is now) holds it. With `raise`, the Space's focus target is activated.
  public mutating func show(
    _ target: SpaceID, raise: Bool, rollback: ActionRollback? = nil, settling: Bool = false,
    desktop: some SpaceDesktop
  ) -> TransitionResult {
    let rollback = rollback ?? ActionRollback(model: model, setup: setup)
    guard !settling else { return refuse(.settling, rollback, desktop) }
    guard setup.show(target) else { return refuse(.noDisplay, rollback, desktop) }
    model.focusSpace(target)
    let result = showShown(rollback: rollback, desktop: desktop)
    guard case .success(let report) = result, raise, let space = model.space(target) else {
      return result
    }
    func available(_ id: WindowID) -> Bool {
      concealer.concealed[id] == nil && isRevealable(id, desktop: desktop)
    }
    let preferred = space.lastFocus
    if let id = preferred, available(id) {
      desktop.activate(id, after: rollback)
    } else if let id = space.recency.first(where: { $0 != preferred && available($0) }) {
      if desktop.activate(id, after: rollback) { model.focus(id) }
    } else {
      var parked = report.parked
      // Ending Compare returned a borrowed partner to its hidden Space before this switch.
      if let partner = rollback.panes?.partner, concealer.concealed[partner] != nil,
        !parked.contains(partner)
      {
        parked.append(partner)
      }
      if !parked.isEmpty, let stuck = desktop.releaseFocus(from: parked) {
        return undoFocus(report, window: stuck, rollback: rollback, desktop: desktop)
      }
    }
    return result
  }

  /// Only plain focus can share its AX sample with the outline across the transaction.
  package func isPlainFocus(_ window: WindowID) -> Bool {
    guard comparison.id == nil, !isComparing(window),
      let space = model.memberSpaceID(containing: window), isShown(space)
    else { return false }
    return !followsFocus.contains(space)
      && model.space(space)?.stackGroup(containing: window) == nil
      && concealer.concealed[window] == nil && !overflowed.contains(window)
  }

  /// Records focus landing on `window` from outside Ballast; a hidden Space it belongs to is
  /// shown, without activating anything (the app already has focus).
  public mutating func focus(
    _ window: WindowID, settling: Bool = false, desktop: some SpaceDesktop
  ) -> ExternalFocus {
    let rollback = ActionRollback(model: model, setup: setup)
    guard model.focus(window) else { return .ignored }
    let space = model.focusedSpace
    let grouped = model.space(space)?.stackGroup(containing: window) != nil
    let shown = isShown(space)
    if grouped
      && (!shown || concealer.concealed[window] != nil
        || rollback.model.space(space)?.lastFocus != window)
      || (!shown && overflowed.contains(window))
    {
      guard !settling else { return .switched(refuse(.settling, rollback, desktop)) }
      return .layout
    }
    guard !shown else { return .focused }
    return .switched(
      show(
        model.focusedSpace, raise: false, rollback: rollback, settling: settling,
        desktop: desktop))
  }

  mutating func undoFocus(
    _ report: SwitchReport, window: WindowID, rollback: ActionRollback,
    desktop: some SpaceDesktop, relocating: [WindowFrame] = []
  ) -> TransitionResult {
    undoMove(report, rollback, desktop, relocating: relocating) { stranded in
      .failed(
        SwitchFailure(window: window, step: .focus, error: .frame(.rejected), stranded: stranded))
    }
  }

  mutating func undoMove(
    _ report: SwitchReport, _ rollback: ActionRollback?, _ desktop: some SpaceDesktop,
    relocating: [WindowFrame] = [],
    refusal: ([WindowID]) -> TransitionRefusal = TransitionRefusal.notSaved
  ) -> TransitionResult {
    let stranded = concealer.undo(
      report, desktop.screens, desktop.client, relocating: relocating[...])
    desktop.moveFailed()
    return refuse(refusal(stranded), rollback, desktop)
  }

  mutating func refuse(
    _ refusal: TransitionRefusal, _ rollback: ActionRollback?, _ desktop: some SpaceDesktop
  ) -> TransitionResult {
    rollback?.restore(&model, &setup)
    if let original = rollback?.anchors { anchors = original }
    save(to: desktop)
    return .failure(refusal)
  }
}
