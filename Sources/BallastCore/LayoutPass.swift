import CoreGraphics

public struct LayoutKey: Hashable, Sendable {
  public let space: SpaceID
  public let role: ScreenRole

  public init(space: SpaceID, role: ScreenRole) {
    self.space = space
    self.role = role
  }
}

extension LayoutInput {
  public init(
    screen: ScreenArea, screens: [ScreenArea], config: Configuration, windows: [WindowID],
    floating: Set<WindowID>, minimums: [WindowID: CGSize], frames: [WindowID: CGRect],
    anchors: [WindowID: WindowAnchor] = [:]
  ) {
    self.init(
      bounds: screen.visible, reserved: screen.reserved(autoHide: config.barAutoHide),
      gap: CGFloat(config.innerGap), outerGap: CGFloat(config.outerGap), windows: windows,
      floating: floating, minimums: minimums, frames: frames, preferences: config.layouts)
    self.anchors = anchors
    (displayLeft, displayRight) = screen.neighbours(in: screens)
  }

  /// Keep the target as the sizing key, even if only the selection is eligible to show.
  mutating func project(_ groups: [StackGroup]) -> [WindowID: WindowID] {
    guard !groups.isEmpty else { return [:] }
    var selected: [WindowID: WindowID] = [:]
    for group in groups {
      let tile = group.members[0]
      selected[tile] = group.active
      if let shared = anchor(for: group.members) { anchors[tile] = shared }
      var size = CGSize.zero
      for member in group.members {
        tileIDs[member] = tile
        if let minimum = minimums[member] {
          size.width = max(size.width, minimum.width)
          size.height = max(size.height, minimum.height)
        }
      }
      minimums[tile] = size
    }
    windows = windows.compactMap { window in
      guard let tile = tileIDs[window] else { return window }
      return selected[tile] == window ? tile : nil
    }
    return selected
  }
}

extension Arrangement {
  mutating func showSelections(
    _ selected: [WindowID: WindowID], groups: [StackGroup], anchors: [WindowID: WindowAnchor]
  ) {
    guard !selected.isEmpty else { return }
    if !anchorOutcomes.isEmpty {
      for group in groups {
        let tile = group.members[0]
        guard let shared = anchorOutcomes.removeValue(forKey: tile),
          let frame = tiles.first(where: { $0.window == tile })?.frame
        else { continue }
        for member in group.members {
          anchorOutcomes[member] = anchors[member]?.outcome(
            in: workArea.size, frame: frame, width: shared.width, height: shared.height)
        }
      }
    }
    for i in tiles.indices {
      if let window = selected[tiles[i].window] {
        tiles[i] = WindowFrame(window, tiles[i].frame)
      }
    }
    for i in overflow.indices { overflow[i] = selected[overflow[i]] ?? overflow[i] }
    if let window = raised { raised = selected[window] ?? window }
  }
}

struct PendingAnchor: Equatable, Sendable {
  let window: WindowID
  let key: LayoutKey
  /// A resize in flight must still finish on the original display handle.
  let screen: UInt32
  let layout: LayoutName
  let area: CGSize
  let original, anchor: WindowAnchor
  let axis: GridLayout.Axis
  let before: CGFloat

  func length(of frame: CGRect) -> CGFloat {
    axis == .columns ? frame.width : frame.height
  }

  func changedSize(from start: CGRect, to end: CGRect) -> Bool {
    length(of: start) != length(of: end)
  }
}

extension FrameReport {
  /// A later eligibility check can time out even if the frame was readable or already parked.
  package mutating func noteSkipped(
    in space: Space, current: [WindowID: CGRect], client: some FrameClient
  ) {
    for id in space.windows
    where current[id] == nil && outcomes[id] == nil && !client.isAvailable(id.pid) {
      outcomes[id] = .failed(.unresponsive)
    }
  }

  package func unresponsive(in space: Space, includingRetries: Bool = false) -> Set<WindowID> {
    guard !outcomes.isEmpty else { return [] }
    return Set(
      space.windows.filter {
        outcomes[$0] == .failed(.unresponsive) && (includingRetries || !retrying.contains($0))
      })
  }
}

/// A proposed arrangement. Computing one never advances the live viewport or consumes a
/// pending float restoration. SpaceSession installs it only after the visibility switch.
public struct LayoutPass {
  let key: LayoutKey
  let state: SpaceLayoutState
  let trackMove: TrackMove?
  let members: [WindowID]
  let unresponsive: Set<WindowID>
  let rejectedRead: Bool
  let unreadableHides: [WindowID]
  private let slideOrder: [WindowID]
  let overflow: [WindowID]
  let inactive: [WindowID]
  let anchorArea: AnchorArea
  let resizedAnchor: PendingAnchor?
  private(set) var reusedResizes: [WindowID: PendingAnchor] = [:]
  let followsFocus: Bool
  public let placed: [WindowFrame]
  public let raised: WindowID?

  public init(
    space: Space, screen: UInt32, role: ScreenRole, layout: LayoutName, state: SpaceLayoutState,
    input: LayoutInput,
    motion: FrameApplier? = nil, reads: FrameReport = FrameReport(),
    adjust: (inout SpaceLayoutState, inout LayoutInput) -> Void = { _, _ in }
  ) {
    key = LayoutKey(space: space.id, role: role)
    members = input.windows
    inactive = space.inactiveMembers(in: layout)
    slideOrder = space.stackGroups.isEmpty ? members : space.windows
    var state = state
    state.select(layout)
    let missing = reads.unresponsive(in: space, includingRetries: true)
    unresponsive = missing.subtracting(reads.retrying)
    rejectedRead =
      !reads.outcomes.isEmpty
      && space.windows.contains(where: { reads.outcomes[$0] == .failed(.rejected) })
    if !missing.isEmpty {
      // Ask the layout which visible windows must park before dropping unreadable bystanders.
      var projection = input
      projection.windows = space.windows.filter { input.frames[$0] != nil || missing.contains($0) }
      var projected = state
      let full = projected.arrange(projection, in: space, focus: space.lastFocus)
      unreadableHides = (inactive + full.overflow).filter(missing.contains)
    } else {
      unreadableHides = []
    }
    var proposed = input
    if let motion, motion.isAnimating, !input.anchors.isEmpty, state.maximized == nil {
      for window in members {
        guard let pending = motion.pendingResize(window), pending.key == key,
          pending.screen == screen, pending.layout == layout,
          pending.original == input.anchors[window],
          !input.floating.contains(window),
          pending.area
            == LayoutGeometry.workArea(
              bounds: input.bounds, reserved: input.reserved, gap: input.gap,
              outerGap: input.outerGap
            ).area.size
        else { continue }
        proposed.anchors[window] = pending.anchor
        reusedResizes[window] = pending
      }
    }
    var resize: (WindowID, WindowAnchor, GridLayout.Axis, CGFloat)?
    var move: TrackMove?
    var arrangement = state.arrange(
      proposed, in: space, focus: space.lastFocus,
      onResize: { resize = ($0, $1, $2, $3) },
      adjust: { state, input in
        adjust(&state, &input)
        move = input.trackMove
      })
    trackMove = move
    if let (window, anchor, axis, before) = resize, let original = input.anchors[window] {
      resizedAnchor = PendingAnchor(
        window: window, key: key, screen: screen, layout: layout, area: arrangement.workArea.size,
        original: original, anchor: anchor, axis: axis, before: before)
    } else {
      resizedAnchor = nil
    }
    self.state = state
    followsFocus =
      layout == .monocle || layout == .scrolling || state.maximized != nil
      || !arrangement.overflow.isEmpty || !space.stackGroups.isEmpty
    var revealedOverflow: WindowID?
    if let focus = space.lastFocus, let i = arrangement.overflow.firstIndex(of: focus) {
      revealedOverflow = focus
      arrangement.overflow.remove(at: i)
      arrangement.floats.append(WindowFrame(focus, arrangement.workArea))
      arrangement.anchorOutcomes[focus] = input.anchors[focus]?.outcome(
        in: arrangement.workArea.size, frame: arrangement.workArea)
      arrangement.raised = focus
    }
    anchorArea = AnchorArea(
      screen: screen, size: arrangement.workArea.size, layout: state.layout,
      suspended: state.isMonocle || state.layout == .floating || state.maximized != nil,
      revealedOverflow: revealedOverflow, outcomes: arrangement.anchorOutcomes)
    placed = arrangement.tiles + arrangement.floats
    raised = arrangement.raised
    overflow = arrangement.overflow
  }

  public func slide(
    from previous: SpaceLayoutState, current: [WindowID: CGRect], screen: ScreenArea,
    concealed: [WindowID: Concealment]
  ) -> WindowSlide? {
    guard previous.layout == .scrolling, state.layout == .scrolling,
      let slide = WindowSlide(
        from: previous.scrollSizing.anchor, to: state.scrollSizing.anchor, order: slideOrder,
        screen: screen)
    else { return nil }
    let moves = placed.contains { tile in
      concealed[tile.window] != nil
        || (current[tile.window].map { !FrameApplier.same($0, tile.frame) } ?? false)
    }
    return moves || overflow.contains(where: { concealed[$0] == nil }) ? slide : nil
  }
}

public enum LayoutFocus: Sendable {
  case none, observed, activate
}

extension SpaceSession {
  /// Consume each event once, even when several Spaces share a pass report.
  package mutating func scheduleReflow(after report: inout FrameReport) -> Bool {
    guard !report.raisedMinimums.isEmpty || !report.interrupted.isEmpty else { return false }
    var schedule = false
    for window in report.raisedMinimums {
      guard let space = model.spaceID(containing: window), isShown(space) else { continue }
      if reflows.enqueue(space) { schedule = true }
    }
    report.raisedMinimums.removeAll()
    for window in report.interrupted {
      guard let space = model.spaceID(containing: window), isShown(space),
        concealer.concealed[window] == nil
      else { continue }
      if reflows.interrupted(
        window, in: space, unresponsive: report.outcomes[window] == .failed(.unresponsive))
      {
        schedule = true
      }
    }
    report.interrupted.removeAll()
    return schedule
  }

  mutating func forgetLayout(_ window: WindowID, in space: SpaceID) {
    for key in layoutStates.keys where key.space == space { layoutStates[key]?.forget(window) }
    reflows.forget(window, in: space)
    placedFrames[space]?.removeAll { $0.window == window }
  }

  /// Every display's state for `space`, hidden or shown.
  mutating func exchangeLayout(_ old: WindowID, for window: WindowID, in space: SpaceID) {
    for key in layoutStates.keys where key.space == space {
      layoutStates[key]?.exchange(old, for: window)
    }
  }

  /// A replacement keeps the Space slot, but none of the previous window's frames.
  mutating func forgetPlacement(_ window: WindowID) {
    anchors[window] = nil
    if let space = model.spaceID(containing: window) { forgetLayout(window, in: space) }
    overflowed.remove(window)
    concealer.forget(window)
    borrowed.removeAll { $0.tile == window }
  }

  public mutating func remove(_ window: WindowID) {
    forgetPlacement(window)
    model.remove(window)
  }

  /// A click on a shown Space already happened. Only the layout can still be refused.
  package func focusRollback(_ before: ActionRollback?, focus: LayoutFocus) -> ActionRollback? {
    guard focus == .observed, let before, before.visible.values.contains(model.focusedSpace) else {
      return before
    }
    return nil
  }

  /// A snapshot also protects non-focus actions, such as toggling a float.
  public mutating func place(
    _ pass: LayoutPass, rollback committed: ActionRollback? = nil,
    focus intent: LayoutFocus = .none, desktop: some SpaceDesktop,
    resizeOutcome: () -> FrameOutcome? = { nil },
    apply: ([WindowID]) -> Void
  ) -> TransitionResult {
    let space = pass.key.space
    // Keep the entire home arrangement, including the borrowed tile and its neighbours.
    if reservesLayout(space) { return .success(SwitchReport()) }
    let rollback = focusRollback(committed, focus: intent)
    if committed != nil,
      pass.rejectedRead || pass.unreadableHides.contains(where: concealer.needsHide)
    {
      return refuse(.notPrepared, rollback, desktop)
    }
    if let resize = pass.resizedAnchor {
      guard isShown(space), setup.current?.resolution.spaces[space]?.role == pass.key.role,
        setup.current?.display(of: space) == resize.screen,
        anchors[resize.window] == resize.original,
        model.spaceID(containing: resize.window) == space, !isComparing(resize.window),
        !pass.anchorArea.suspended, pass.anchorArea.revealedOverflow != resize.window,
        let tile = pass.placed.first(where: { $0.window == resize.window })
      else { return .failure(.notPrepared) }
      if let area = anchorAreas[space],
        area.layout != pass.state.layout || area.screen != resize.screen
          || area.size != pass.anchorArea.size || area.suspended
      {
        return .failure(.notPrepared)
      }
      // Compare logical tiles, not the app frame: a drag may already be at its new goal.
      if resize.length(of: tile.frame) == resize.before {
        return .success(SwitchReport())
      }
    }
    var hide = pass.overflow.filter(concealer.needsHide)
    hide += pass.inactive.filter(concealer.needsHide)
    // A filtered tile may still be visible if its minimize state was unreadable.
    func omittedTile(_ id: WindowID) -> Bool {
      guard pass.state.layout != .floating, !pass.members.contains(id),
        let current = model.space(space)
      else { return false }
      return current.windows.contains(id) && !current.floating.contains(id)
    }
    if let failure = desktop.deferredHide(where: { hide.contains($0) || omittedTile($0) }) {
      return refuse(failure, rollback, desktop)
    }
    for (id, record) in concealer.concealed
    where record.method == .unverified && omittedTile(id) {
      let error: ConcealError
      switch hideEligibility(id, desktop: desktop) {
      case .excluded: continue
      case .failed(let cause): error = .frame(cause)
      case .eligible, .missingKey:
        switch desktop.client.isMinimized(id) {
        case .success(true): continue
        case .success(false): error = .unprepared
        case .failure(let cause): error = .frame(cause)
        }
      }
      let failure = SwitchFailure(window: id, step: .conceal, error: error, stranded: [id])
      return refuse(.failed(failure), rollback, desktop)
    }
    var groupTile: WindowFrame?
    if let committed {
      guard let focus = model.focusTarget,
        let tile = pass.placed.first(where: { $0.window == focus })
      else {
        return refuse(.notPrepared, rollback, desktop)
      }
      if model.space(space)?.stackGroup(containing: focus) != nil {
        guard desktop.canRecordHide(focus), isRevealable(focus, desktop: desktop) else {
          return refuse(.notPrepared, rollback, desktop)
        }
        if pass.state.layout != .floating { groupTile = tile }
      }
      // Selecting overflow on a hidden Space must not first show its old front window.
      if !isShown(space) {
        guard setup.show(space) else { return refuse(.noDisplay, rollback, desktop) }
        guard let plan = plan(screens: desktop.screens) else {
          return refuse(.noScreens, rollback, desktop)
        }
        if let failure = desktop.deferredHide(in: plan, rollback: committed) {
          return refuse(failure, rollback, desktop)
        }
        hide += plan.conceal.filter {
          guard !model.isAttached($0), let old = model.spaceID(containing: $0) else { return false }
          return committed.visible.values.contains(old)
        }
      }
    }
    var reveal: [WindowID] = []
    var targets: [WindowID: CGRect] = [:]
    for tile in pass.placed where concealer.concealed[tile.window] != nil {
      reveal.append(tile.window)
      targets[tile.window] = tile.frame
    }
    // After Show All the new selection may already be on screen, outside its tile.
    var relocating: [WindowFrame] = []
    if let tile = groupTile, concealer.concealed[tile.window] == nil {
      guard case .success(let frame) = desktop.client.frame(of: tile.window) else {
        return refuse(.notPrepared, rollback, desktop)
      }
      if !FrameApplier.same(frame, tile.frame) {
        relocating.append(WindowFrame(tile.window, frame))
        targets[tile.window] = tile.frame
      }
    }
    // A slide between visible columns still needs the pre-move hook.
    if hide.isEmpty, reveal.isEmpty, relocating.isEmpty,
      !desktop.willMove(hiding: [], showing: [], from: [], to: [])
    {
      return refuse(.notPrepared, rollback, desktop)
    }
    guard
      var switched = switchWindows(
        hiding: hide, showing: reveal, targets: targets, relocating: relocating,
        exact: { $0 == groupTile?.window }, committed: committed, desktop: desktop)
    else { return refuse(.notPrepared, rollback, desktop) }
    if let failure = switched.failure { return refuse(.failed(failure), rollback, desktop) }
    // A refused activation must undo the reveals before publishing the new history.
    if intent == .activate, let focus = model.focusTarget,
      concealer.concealed[focus] != nil || !desktop.activate(focus, after: rollback)
    {
      let failure = SwitchFailure(window: focus, step: .focus, error: .frame(.rejected))
      let rolledBack = concealer.rollback(
        &switched, failure, desktop.screens, desktop.client, relocating: relocating[...])
      desktop.moveFailed()
      return refuse(.failed(rolledBack), rollback, desktop)
    }
    // Keep the pre-switch recovery record until the resize accepts the new visibility.
    if let moved = relocating.first { reveal.append(moved.window) }
    let visibilityChanged = committed != nil || !hide.isEmpty || !reveal.isEmpty
    let saved: Bool
    if let resize = pass.resizedAnchor {
      apply(reveal)
      switch resizeOutcome() {
      case .animating: saved = !visibilityChanged || save(to: desktop)
      case .failed, nil:
        let stranded = concealer.undo(
          switched, desktop.screens, desktop.client, relocating: relocating[...],
          interrupted: switched.interrupted)
        desktop.moveFailed()
        let refusal: TransitionRefusal =
          stranded.isEmpty ? .notPrepared : .cancelled(stranded: stranded)
        return refuse(refusal, rollback, desktop)
      case .moved, .unchanged, .clamped: saved = saveResize(resize, to: desktop)
      }
    } else {
      saved = !visibilityChanged || save(to: desktop)
    }
    if !saved {
      let stranded = concealer.undo(
        switched, desktop.screens, desktop.client, relocating: relocating[...])
      desktop.moveFailed()
      let result = refuse(.notSaved(stranded: stranded), rollback, desktop)
      if intent == .activate, let back = rollback?.model.focusTarget,
        concealer.concealed[back] == nil
      {
        desktop.activate(back)
      }
      return result
    }
    if pass.resizedAnchor == nil { apply(reveal) }
    commit(pass)
    if rollback != nil { syncAttached(desktop: desktop) }
    return .success(switched)
  }

  package mutating func finishResizes(
    _ report: FrameReport, in space: SpaceID? = nil, desktop: some SpaceDesktop
  ) -> Bool {
    var saved = true
    for resize in report.completedResizes where space == nil || resize.key.space == space {
      let space = resize.key.space
      let window = resize.window
      guard anchors[window] == resize.original, model.spaceID(containing: window) == space,
        isShown(space), setup.current?.resolution.spaces[space]?.role == resize.key.role,
        setup.current?.display(of: space) == resize.screen,
        !reservesLayout(space), !isComparing(window), concealer.concealed[window] == nil,
        model.space(space)?.floating.contains(window) == false,
        let area = anchorAreas[space], area.screen == resize.screen,
        area.layout == resize.layout, area.size == resize.area, !area.suspended,
        area.revealedOverflow != window, let outcome = area.outcomes[window],
        resize.anchor.matches(outcome, in: area.size)
      else { continue }
      if !saveResize(resize, to: desktop) { saved = false }
    }
    return saved
  }

  private mutating func saveResize(_ resize: PendingAnchor, to desktop: some SpaceDesktop) -> Bool {
    anchors[resize.window] = resize.anchor
    guard save(to: desktop) else {
      anchors[resize.window] = resize.original
      return false
    }
    return true
  }

  mutating func commit(_ pass: LayoutPass) {
    let space = pass.key.space
    if let move = pass.trackMove { model.reorderTile(move.tile, after: move.after) }
    overflowed.subtract(pass.members)
    if let current = model.space(space) {
      for group in current.stackGroups { overflowed.subtract(group.members) }
      // Membership changes apply to every display, but only this pass arranged its tiles.
      for key in layoutStates.keys where key.space == space && key != pass.key {
        layoutStates[key]?.reconcileStacks(in: current)
        for window in current.floating { layoutStates[key]?.forgetTileSizing(window) }
      }
    }
    overflowed.formUnion(pass.overflow.filter { concealer.concealed[$0] != nil })
    layoutStates[pass.key] = pass.state
    placedFrames[space] = pass.placed.isEmpty ? nil : pass.placed
    anchorAreas[space] = pass.placed.isEmpty ? nil : pass.anchorArea
    reflows.arranged(space, pass.members, unresponsive: pass.unresponsive)
    if pass.followsFocus { followsFocus.insert(space) } else { followsFocus.remove(space) }
  }
}
