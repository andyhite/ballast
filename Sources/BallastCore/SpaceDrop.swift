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
    var state = moveState(LayoutKey(space: id, screen: screen.id), config: config)
    state.select(working.layout(of: id, resolved: resolved))
    let input = LayoutInput(
      screen: screen, screens: desktop.screens, config: config,
      windows: space.windows.filter { frames[$0] != nil }, floating: space.floating,
      minimums: minimums, frames: frames, anchors: anchors)
    return SpaceMiniature(model: model, dragging: window, to: id, state: state, input: input)
  }

  /// A release never selects a Space. Keep the old model throughout the switch, including
  /// the pending recovery write. Publish neither layout until both moves are durable.
  public mutating func drop(
    _ drop: SpaceDrop, tracker: some WindowTracking, desktop: some SpaceDesktop,
    config: Configuration = .defaults, working: WorkingLayouts = WorkingLayouts(),
    minimums: [WindowID: CGSize] = [:]
  ) -> TransitionResult {
    let window = drop.dragged.window
    var frames: [WindowID: CGRect] = [:]
    func liveName(_ id: WindowID) -> WindowName? {
      guard tracker.isPresent(id), desktop.key(id) != nil else { return nil }
      return tracker.name(of: id)
    }
    guard drop.matches(model), let arrangement = setup.current,
      let current = miniature(
        dragging: window, to: drop.to, desktop: desktop, config: config, working: working,
        minimums: minimums, frames: &frames),
      current.drop(drop.target, name: liveName) == drop,
      let next = current.proposed(drop.target)
    else { return .failure(.notPrepared) }
    if isShown(drop.from),
      let failure = moveFrames(
        drop.source.windows.lazy.filter { $0 != window }, desktop: desktop, into: &frames)
    {
      return .failure(failure)
    }

    let hide = !isShown(drop.to) && concealer.needsHide(window)
    var move = PreparedMove(hide: hide ? [window] : [])
    if case .exchange(let other) = drop.target, !isShown(drop.from), concealer.needsHide(other) {
      move.hide.append(other)
    }
    for id in [drop.to, drop.from] where isShown(id) {
      guard let space = next.space(id), let resolved = arrangement.resolution.spaces[id],
        let screen = desktop.screens.first(where: { $0.id == arrangement.display(of: id) })
      else { return .failure(.noScreens) }
      let layout = working.layout(of: id, resolved: resolved)
      if id == drop.from, layout == .floating, case .exchange = drop.target {
        return .failure(.notPrepared)
      }
      let key = LayoutKey(space: id, screen: screen.id)
      var state = moveState(key, config: config)
      if case .exchange(let other) = drop.target {
        if id == drop.to {
          state.exchange(other, for: window)
        } else {
          state.exchange(window, for: other)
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
        space: space, screen: screen.id, layout: layout, state: state,
        input: input)
      move.add(pass, frames: frames, concealer: concealer)
    }
    guard !move.hide.isEmpty || !move.relocating.isEmpty || save(to: desktop),
      let report = switchWindows(
        hiding: move.hide, showing: move.reveal, targets: move.targets, relocating: move.relocating,
        desktop: desktop)
    else { return refuse(.notPrepared, nil, desktop) }
    if let failure = report.failure { return refuse(.failed(failure), nil, desktop) }

    let rollback = ActionRollback(model: model, setup: setup)
    model = next
    guard report.concealed.count == move.hide.count, save(to: desktop) else {
      let stranded = concealer.undo(
        report, desktop.screens, desktop.client, relocating: move.relocating[...])
      desktop.moveFailed()
      return refuse(.notSaved(stranded: stranded), rollback, desktop)
    }
    if case .exchange(let other) = drop.target {
      exchangeLayout(other, for: window, in: drop.to)
      exchangeLayout(window, for: other, in: drop.from)
    }
    forgetLayout(window, in: drop.from)
    overflowed.remove(window)
    if case .exchange(let other) = drop.target {
      forgetLayout(other, in: drop.to)
      overflowed.remove(other)
    }
    for pass in move.passes { commit(pass) }
    if let focus = model.focusTarget, focus != rollback.model.focusTarget,
      move.targets[focus] != nil
    {
      model.focus(focus)
      desktop.activate(focus)
    }
    return .success(report)
  }
}
