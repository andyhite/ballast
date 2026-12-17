import CoreGraphics

extension SpaceSession {
  /// Capture once for hover. At release, use the same layout and eligibility checks again.
  public func miniature(
    dragging window: WindowID, to id: SpaceID, desktop: some SpaceDesktop,
    config: Configuration = .defaults, working: WorkingLayouts = WorkingLayouts(),
    minimums: [WindowID: CGSize] = [:]
  ) -> SpaceMiniature? {
    var frames: [WindowID: CGRect] = [:]
    return miniature(
      dragging: window, to: id, desktop: desktop, config: config, working: working,
      minimums: minimums, frames: &frames)
  }

  private func miniature(
    dragging window: WindowID, to id: SpaceID, desktop: some SpaceDesktop,
    config: Configuration, working: WorkingLayouts, minimums: [WindowID: CGSize],
    frames: inout [WindowID: CGRect]
  ) -> SpaceMiniature? {
    guard let from = model.spaceID(containing: window), from != id,
      let space = model.space(id), let arrangement = setup.current,
      let origin = arrangement.display(of: from),
      desktop.screens.contains(where: { $0.id == origin }),
      let resolved = arrangement.resolution.spaces[id],
      let screen = desktop.screens.first(where: { $0.id == arrangement.display(of: id) }),
      moveFrames([window], desktop: desktop, into: &frames) == nil, frames[window] != nil,
      moveFrames(space.windows, desktop: desktop, into: &frames) == nil
    else { return nil }
    var state = layoutState(for: id, resolved: resolved, config: config)
    state.select(working.layout(of: id, resolved: resolved))
    let input = LayoutInput(
      screen: screen, screens: desktop.screens, config: config,
      windows: space.windows.filter { frames[$0] != nil }, floating: space.floating,
      minimums: minimums, frames: frames, anchors: anchors)
    return SpaceMiniature(model: model, dragging: window, to: id, state: state, input: input)
  }

  /// A release never selects a Space. Revalidate the snapshot before staging either order.
  public mutating func drop(
    _ drop: SpaceDrop, tracker: some WindowTracking, desktop: some SpaceDesktop,
    config: Configuration = .defaults, working: WorkingLayouts = WorkingLayouts(),
    minimums: [WindowID: CGSize] = [:]
  ) -> TransitionResult {
    let window = drop.dragged.window
    var frames: [WindowID: CGRect] = [:]
    func liveName(_ id: WindowID) -> WindowName? {
      guard tracker.isPresent(id), desktop.recoveryKey(id) != nil else { return nil }
      return tracker.name(of: id)
    }
    guard drop.matches(model),
      let current = miniature(
        dragging: window, to: drop.to, desktop: desktop, config: config, working: working,
        minimums: minimums, frames: &frames),
      current.drop(drop.target, name: liveName) == drop,
      let next = current.proposed(drop.target)
    else { return .failure(.notPrepared) }
    let rollback = ActionRollback(model: model, setup: setup)
    model = next
    var transfers = [window]
    var replacements: [WindowID: WindowID] = [:]
    if case .exchange(let other) = drop.target {
      transfers.append(other)
      // A grouped member leaves its slot with the survivors.
      if drop.source.stackGroup(containing: window) == nil { replacements[window] = other }
      if drop.destination.stackGroup(containing: other) == nil { replacements[other] = window }
    }
    return commitMove(
      in: [drop.to, drop.from], transfers: transfers, replacements: replacements, frames: frames,
      rollback: rollback, desktop: desktop, config: config, working: working, minimums: minimums)
  }

  /// The Spaces a committed drop arranged itself: source and destination, only while shown.
  /// A drop never selects a Space, so asking after the commit gives the same answer.
  package func shownSpaces(affectedBy drop: SpaceDrop) -> Set<SpaceID> {
    Set([drop.from, drop.to].filter(isShown))
  }

  /// Finish the move staged by WindowActions. Following changes the shown Space in the
  /// same transaction, so the send and follow succeed or roll back together.
  public mutating func send<Desktop: SpaceDesktop>(
    _ window: WindowID, from source: SpaceID, to target: SpaceID, follow: Bool,
    rollback: ActionRollback, desktop: Desktop, following: Desktop? = nil,
    config: Configuration = .defaults, working: WorkingLayouts = WorkingLayouts(),
    minimums: [WindowID: CGSize] = [:]
  ) -> (sent: TransitionResult, followed: TransitionResult?) {
    let desktop = following ?? desktop
    // Only Move Group leaves the sent window grouped at its destination.
    let members = model.space(target)?.stackGroup(containing: window)?.members ?? [window]
    if follow {
      guard setup.show(target) else { return (refuse(.noDisplay, rollback, desktop), nil) }
      model.focus(window)
    }
    let result = commitMove(
      in: [target, source], transfers: members, follow: follow, rollback: rollback,
      desktop: desktop, config: config, working: working, minimums: minimums)
    if follow, case .success = result { return (result, result) }
    return (result, nil)
  }

  /// Stack edits, including creation of the first group, must commit visibility and
  /// membership together. Unrelated arrangements still use the animated tile pass.
  package mutating func arrangeDetached(
    rollback: ActionRollback, desktop: some SpaceDesktop, config: Configuration = .defaults,
    working: WorkingLayouts = WorkingLayouts(), minimums: [WindowID: CGSize] = [:]
  ) -> TransitionResult? {
    guard
      let old = rollback.model.spaces.first(where: {
        $0.stackGroups != model.space($0.id)?.stackGroups
      })
    else { return nil }
    return commitMove(
      in: [old.id], transfers: [], rollback: rollback, desktop: desktop, config: config,
      working: working, minimums: minimums)
  }

  private mutating func commitMove(
    in spaces: [SpaceID], transfers: [WindowID], replacements: [WindowID: WindowID] = [:],
    frames snapshot: [WindowID: CGRect]? = nil, follow: Bool = false, rollback: ActionRollback,
    desktop: some SpaceDesktop, config: Configuration, working: WorkingLayouts,
    minimums: [WindowID: CGSize]
  ) -> TransitionResult {
    guard let arrangement = setup.current else { return refuse(.noDisplay, rollback, desktop) }
    var frames = snapshot ?? [:]
    var move = PreparedMove(hide: [])
    for id in rollback.visible.values where !isShown(id) {
      guard let displaced = model.space(id) else { continue }
      for window in displaced.windows
      where concealer.needsHide(window) && !desktop.hasCarriedPark(window) {
        guard case .success(let eligible) = desktop.desktopPlacement(window) else {
          return refuse(.notPrepared, rollback, desktop)
        }
        if eligible { move.hide.append(window) }
      }
    }
    let displacedCount = move.hide.count
    for window in transfers {
      guard let id = model.spaceID(containing: window), arrangement.display(of: id) != nil
      else { return refuse(.noDisplay, rollback, desktop) }
      if !isShown(id), concealer.needsHide(window) { move.hide.append(window) }
    }
    if let failure = desktop.deferredHide(where: { move.hide.contains($0) }) {
      return refuse(failure, rollback, desktop)
    }
    if snapshot == nil, let failure = moveFrames(transfers, desktop: desktop, into: &frames) {
      return refuse(failure, rollback, desktop)
    }
    guard transfers.allSatisfy({ desktop.recoveryKey($0) != nil && frames[$0] != nil })
    else { return refuse(.notPrepared, rollback, desktop) }

    for id in spaces where isShown(id) {
      guard let space = model.space(id), let resolved = arrangement.resolution.spaces[id],
        let screen = desktop.screens.first(where: { $0.id == arrangement.display(of: id) })
      else { return refuse(.noScreens, rollback, desktop) }
      // A miniature already read the destination, including its exclusions.
      if snapshot == nil || id != spaces.first,
        let failure = moveFrames(space.windows, desktop: desktop, into: &frames)
      {
        return refuse(failure, rollback, desktop)
      }
      for group in rollback.model.space(id)?.stackGroups ?? []
      where !space.stackGroups.contains(group) {
        for member in group.members where model.spaceID(containing: member) == id {
          if (space.stackGroup(containing: member)?.active ?? member) == member,
            frames[member] == nil
          {
            return refuse(.notPrepared, rollback, desktop)
          }
        }
      }
      let layout = working.layout(of: id, resolved: resolved)
      if transfers.isEmpty {
        // Joining appends one member. Don't block ordinary moves on a minimized sibling.
        let previous = rollback.model.space(id)
        for group in space.stackGroups {
          guard space.run(of: group) != nil, let first = group.members.first,
            let last = group.members.last
          else { return refuse(.notPrepared, rollback, desktop) }
          let old = previous?.stackGroup(containing: first)
          if old?.members.contains(last) == true { continue }
          guard group.members.allSatisfy({ frames[$0] != nil }) else {
            return refuse(.notPrepared, rollback, desktop)
          }
        }
      }
      if snapshot != nil, transfers.count == 2, layout == .floating {
        return refuse(.notPrepared, rollback, desktop)
      }
      var state = layoutState(for: id, resolved: resolved, config: config)
      for window in rollback.detached { state.detach(window) }
      for old in transfers where rollback.model.spaceID(containing: old) == id {
        if let incoming = replacements[old] {
          state.exchange(old, for: incoming)
        } else {
          state.forget(old)
        }
      }
      var input = LayoutInput(
        screen: screen, screens: desktop.screens, config: config,
        windows: space.windows.filter { frames[$0] != nil }, floating: space.floating,
        minimums: minimums, frames: frames, anchors: anchors)
      for member in input.windows where layout == .floating || space.floating.contains(member) {
        if let goal = desktop.destination(of: member) { input.frames[member] = goal }
      }
      let pass = LayoutPass(
        space: space, screen: screen.id, role: resolved.role, layout: layout, state: state,
        input: input)
      move.add(pass, frames: frames, concealer: concealer)
    }
    var focus = model.focusTarget
    if !follow, !transfers.isEmpty, focus != rollback.model.focusTarget,
      let candidate = focus, move.targets[candidate] == nil
    {
      focus = model.space(model.focusedSpace)?.recency.first { move.targets[$0] != nil }
    }
    let activate = follow || (focus != nil && focus != rollback.model.focusTarget)
    if activate, let focus {
      guard move.targets[focus] != nil else { return refuse(.notPrepared, rollback, desktop) }
      model.focus(focus)
    }
    guard !move.hide.isEmpty || !move.relocating.isEmpty || save(committed: rollback, to: desktop),
      let report = switchWindows(
        hiding: move.hide, showing: move.reveal, targets: move.targets, relocating: move.relocating,
        exact: { _ in true }, committed: rollback, desktop: desktop)
    else { return refuse(.notPrepared, rollback, desktop) }
    if let failure = report.failure { return refuse(.failed(failure), rollback, desktop) }
    // Only bystanders on displaced Spaces may stay user-minimized instead of parking.
    let requiredHides = move.hide.dropFirst(displacedCount)
    let hidden =
      report.concealed.count + report.skippedMinimized == move.hide.count
      && (report.skippedMinimized == 0 || requiredHides.allSatisfy { !concealer.needsHide($0) })
    guard hidden, save(to: desktop) else {
      return undoMove(
        report, rollback, desktop, relocating: move.relocating,
        refusal: hidden ? TransitionRefusal.notSaved : TransitionRefusal.incompleteHide)
    }
    if activate, let focus, !desktop.activate(focus, after: rollback) {
      return undoFocus(
        report, window: focus, rollback: rollback, desktop: desktop, relocating: move.relocating)
    }
    if focus == nil, !transfers.isEmpty, !report.concealed.isEmpty,
      let stuck = desktop.releaseFocus(from: report.concealed)
    {
      return undoFocus(
        report, window: stuck, rollback: rollback, desktop: desktop, relocating: move.relocating)
    }
    syncAttached(desktop: desktop)
    for window in rollback.detached {
      guard let source = rollback.model.spaceID(containing: window) else { continue }
      for key in layoutStates.keys where key.space == source && key != move.passes.first?.key {
        layoutStates[key]?.detach(window)
      }
    }
    for window in transfers {
      guard let source = rollback.model.spaceID(containing: window) else { continue }
      if let incoming = replacements[window] {
        exchangeLayout(window, for: incoming, in: source)
      }
      forgetLayout(window, in: source)
      overflowed.remove(window)
    }
    for pass in move.passes { commit(pass) }
    return .success(report)
  }
}
