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
}

extension SpaceDesktop {
  public var workingLayouts: WorkingLayouts? { nil }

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
    for record in carried.leftover.hidden where record.parked == nil && !record.minimized {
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
  /// Sizing and viewport belong to a Space on one display. Only a successful pass replaces
  /// the frames used for navigation, miniatures and minimize notifications.
  public var layoutStates: [LayoutKey: SpaceLayoutState] = [:]
  public var placedFrames: [SpaceID: [WindowFrame]] = [:]
  public internal(set) var anchors: [WindowID: WindowAnchor] = [:]
  var anchorAreas: [SpaceID: AnchorArea] = [:]
  public var reflows = MinimizeReflow()
  public internal(set) var followsFocus: Set<SpaceID> = []
  public internal(set) var comparison = CompareSession()
  /// Compare owes the tile a return even when another tab now owns its physical key.
  var borrowed: [(tile: WindowID, record: RecoveryRecord)] = []

  public init(model: SpaceModel) { self.model = model }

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

  private func layout(of space: SpaceID, on desktop: some SpaceDesktop) -> LayoutName {
    let resolved = setup.current?.resolution.spaces[space]
    if let working = desktop.workingLayouts, let resolved {
      return working.layout(of: space, resolved: resolved)
    }
    if let display = setup.current?.display(of: space),
      let state = layoutStates[LayoutKey(space: space, screen: display)]
    {
      return state.layout
    }
    return resolved?.layout ?? .stack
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
      liveTile: { key, tile in
        desktop.key(tile) == key && desktop.desktopPlacement(tile) == .success(true)
      },
      now: now, force: force, concealer: &concealer, screens: desktop.screens,
      client: desktop.client)
    for (id, hidden) in taken
    where hidden && isShown(model.spaceID(containing: id)) && !isInactiveMember(id, desktop)
      && isRevealable(id, desktop: desktop)
    {
      _ = concealer.reveal(id, screens: desktop.screens, client: desktop.client)
    }
    return !taken.isEmpty
  }

  /// An unreadable minimize state blocks a move, but isn't evidence of a user hide.
  func minimizedByUser(_ window: WindowID, desktop: some SpaceDesktop) -> Bool? {
    guard case .success(let minimized) = desktop.client.isMinimized(window) else { return nil }
    return minimized && concealer.concealed[window]?.method != .minimized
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
  /// mid-transition comes back to the state before it. False when it was not written or
  /// a pending, hidden or anchored window cannot be named.
  @discardableResult
  public func save(
    pending: [WindowID: CGRect] = [:], committed: ActionRollback? = nil,
    to desktop: some SpaceDesktop
  ) -> Bool {
    let model = committed?.model ?? self.model
    // Never replace the last durable restore frame with an incomplete snapshot.
    var complete = true
    var state = RecoveryState(
      model: model, shown: model.focusedSpace, concealer: concealer, pending: pending,
      anchors: committed?.anchors ?? anchors, carried: desktop.carried
    ) { id in
      let key = desktop.key(id)
      if key == nil, pending[id] != nil || concealer.concealed[id] != nil || anchors[id] != nil {
        complete = false
      }
      return key
    }
    for (tile, original) in borrowed {
      guard let record = original.retargeted(to: desktop.key(tile)) else { return false }
      state.hidden.removeAll { $0.window == record.window }
      state.hidden.append(record)
    }
    return complete && desktop.persist(state)
  }

  /// A missing route or failed read may defer a new placement, but cannot clear a pending hide.
  func hideEligibility(_ id: WindowID, desktop: some SpaceDesktop) -> Result<Bool, FrameError> {
    guard desktop.canRecordHide(id) else { return .success(false) }
    let placement = desktop.desktopPlacement(id)
    if case .failure = placement {
      guard concealer.concealed[id]?.method == .unverified,
        minimizedByUser(id, desktop: desktop) != true
      else { return .success(false) }
    }
    return placement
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
          guard desktop.canRecordHide(id) else { return nil }
          outgoing.append(id)
          continue
        case .failure: return nil
        }
      }
      switch hideEligibility(id, desktop: desktop) {
      case .success(true): outgoing.append(id)
      case .success(false): continue
      case .failure(let error):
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
          let display = setup.current?.display(of: space),
          layoutStates[LayoutKey(space: space, screen: display)]?.layout == .scrolling,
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
      let result = switchWindows(
        hiding: outgoing, showing: incoming, committed: rollback, desktop: desktop,
        isCurrent: isCurrent)
    else { return refuse(.notPrepared, rollback, desktop) }
    if let failure = result.failure { return refuse(.failed(failure), rollback, desktop) }
    // Attached windows follow best-effort: a refusal leaves one where it is.
    if isCurrent() { syncAttached(desktop: desktop) }
    // Eligibility and persistence can both outlive consent, even with no visibility writes.
    if isCurrent(), !save(to: desktop) {
      let stranded = concealer.undo(result, desktop.screens, desktop.client, relocating: [])
      desktop.moveFailed()
      return refuse(.notSaved(stranded: stranded), rollback, desktop)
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
    if case .success = result, raise, let id = model.space(target)?.lastFocus,
      concealer.concealed[id] == nil, isRevealable(id, desktop: desktop)
    {
      desktop.activate(id, after: rollback)
    }
    return result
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

  /// Finishes a send the model already made (`WindowActions.begin`): hides the window when
  /// its new Space is not shown, else shows it there. On failure the model is put back as
  /// `rollback` holds it. A grouped transfer changes both layouts and follows in the same
  /// transaction. For a standalone send, a refused follow leaves the send committed.
  public mutating func send<Desktop: SpaceDesktop>(
    _ window: WindowID, from source: SpaceID, to target: SpaceID, follow: Bool,
    rollback: ActionRollback, desktop: Desktop, following: Desktop? = nil,
    config: Configuration = .defaults, working: WorkingLayouts = WorkingLayouts(),
    minimums: [WindowID: CGSize] = [:]
  ) -> (sent: TransitionResult, followed: TransitionResult?) {
    if rollback.model.space(source)?.stackGroup(containing: window) != nil {
      let result = sendStackMember(
        window, from: source, to: target, follow: follow, rollback: rollback,
        desktop: following ?? desktop, config: config, working: working, minimums: minimums)
      if follow, case .success = result { return (result, result) }
      return (result, nil)
    }
    let shown = isShown(target)
    if !shown, let failure = desktop.deferredHide(where: { $0 == window }) {
      return (refuse(failure, rollback, desktop), nil)
    }
    guard
      let result = switchWindows(
        hiding: shown ? [] : [window], showing: shown ? [window] : [], committed: rollback,
        desktop: desktop)
    else { return (refuse(.notPrepared, rollback, desktop), nil) }
    if let failure = result.failure {
      return (refuse(.failed(failure), rollback, desktop), nil)
    }
    forgetLayout(window, in: source)
    overflowed.remove(window)
    save(to: desktop)
    if follow {
      var committed = ActionRollback(model: model, setup: setup)
      committed.panes = rollback.panes
      let shown = show(target, raise: true, rollback: committed, desktop: following ?? desktop)
      return (.success(result), shown)
    }
    if model.focusedSpace == source, isShown(source), let space = model.space(source) {
      // Standalone sends have no layout pass. Check live eligibility in focus order.
      var frames: [WindowID: CGRect] = [:]
      for member in space.recency {
        let back = space.stackGroup(containing: member)?.active ?? member
        guard concealer.concealed[back] == nil,
          moveFrames([back], desktop: desktop, into: &frames) == nil, frames[back] != nil
        else { continue }
        model.focus(back)
        desktop.activate(back, after: rollback)
        break
      }
    }
    return (.success(result), nil)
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
