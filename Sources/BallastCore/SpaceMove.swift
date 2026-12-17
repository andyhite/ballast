import CoreGraphics

/// The visibility and frame changes for every affected display go through one switch.
struct PreparedMove {
  var hide: [WindowID]
  var reveal: [WindowID] = []
  var targets: [WindowID: CGRect] = [:]
  var relocating: [WindowFrame] = []
  var passes: [LayoutPass] = []

  mutating func add(
    _ pass: LayoutPass, frames: [WindowID: CGRect], concealer: Concealer
  ) {
    passes.append(pass)
    hide += pass.overflow.filter(concealer.needsHide)
    hide += pass.inactive.filter { frames[$0] != nil && concealer.needsHide($0) }
    for tile in pass.placed {
      let target = tile.frame.integral
      targets[tile.window] = target
      if concealer.concealed[tile.window] != nil {
        reveal.append(tile.window)
      } else if let frame = frames[tile.window], !FrameApplier.same(frame, target) {
        relocating.append(WindowFrame(tile.window, frame))
      }
    }
  }
}

extension SpaceSession {
  func moveFrames(
    _ windows: some Sequence<WindowID>, desktop: some SpaceDesktop,
    into frames: inout [WindowID: CGRect]
  ) -> TransitionRefusal? {
    for window in windows where frames[window] == nil {
      switch hideEligibility(window, desktop: desktop) {
      case .eligible: break
      case .excluded: continue
      case .missingKey:
        // A verified park still has a layout slot. Transfers require a live key separately.
        guard !concealer.needsHide(window), desktop.savedKeys[window] != nil else { continue }
      case .failed(let error):
        return .failed(
          SwitchFailure(window: window, step: .conceal, error: .frame(error), stranded: [window]))
      }
      let hidden = concealer.concealed[window]
      switch desktop.client.isMinimized(window) {
      case .failure(let error):
        if hidden?.method == .unverified {
          let failure = SwitchFailure(
            window: window, step: .conceal, error: .frame(error), stranded: [window])
          return .failed(failure)
        }
        guard hidden != nil else { return .notPrepared }
        continue
      case .success(true) where hidden?.method != .minimized: continue
      case .success: break
      }
      if let hidden {
        frames[window] = hidden.restore
      } else {
        guard case .success(let frame) = desktop.client.frame(of: window) else {
          return .notPrepared
        }
        frames[window] = frame
      }
    }
    return nil
  }

  func moveState(_ key: LayoutKey, config: Configuration) -> SpaceLayoutState {
    if let state = layoutStates[key] { return state }
    var state = SpaceLayoutState()
    state.applyPreferences(config.layouts, replacing: LayoutPreferences())
    return state
  }

  /// Prepare both layouts before moving anything: a smaller screen can add overflow, and a
  /// larger one can reveal it. Publish the new roles only after the whole switch succeeds.
  public mutating func moveSpace(
    toDisplayOf target: SpaceID, settling: Bool = false, desktop: some SpaceDesktop,
    config: Configuration = .defaults, working: WorkingLayouts = WorkingLayouts(),
    minimums: [WindowID: CGSize] = [:]
  ) -> TransitionResult {
    guard !settling else { return .failure(.settling) }
    var next = setup
    guard next.moveFocused(model, toDisplayOf: target), let arrangement = next.current else {
      return .failure(.noDisplay)
    }
    guard
      let plan = PlacementPlan(
        model: model, arrangement: arrangement, visible: next.visible, screens: desktop.screens,
        concealed: Set(concealer.concealed.keys), uncertain: concealer.uncertain)
    else { return .failure(.noScreens) }

    if let failure = desktop.deferredHide(where: { id in
      guard !model.isAttached(id), let space = model.spaceID(containing: id) else { return false }
      if plan.conceal.contains(id) { return isShown(space) }
      return !isShown(space) || setup.current?.display(of: space) != arrangement.display(of: space)
    }) {
      return refuse(failure, nil, desktop)
    }
    var move = PreparedMove(hide: plan.conceal.filter { !model.isAttached($0) })
    for destination in plan.targets {
      let id = destination.space
      let screen = destination.screen
      guard !isShown(id) || setup.current?.display(of: id) != screen.id,
        let space = model.space(id), let resolved = arrangement.resolution.spaces[id]
      else { continue }
      var frames: [WindowID: CGRect] = [:]
      if let failure = moveFrames(space.windows, desktop: desktop, into: &frames) {
        return .failure(failure)
      }
      let layout = working.layout(of: id, resolved: resolved)
      var input = LayoutInput(
        screen: screen, screens: desktop.screens, config: config,
        windows: space.windows.filter { frames[$0] != nil }, floating: space.floating,
        minimums: minimums, frames: frames, anchors: anchors)
      let oldScreen = desktop.screens.first { $0.id == setup.current?.display(of: id) }
      if let oldScreen, oldScreen.id != screen.id {
        for window in input.windows where layout == .floating || space.floating.contains(window) {
          let frame = desktop.destination(of: window) ?? frames[window]
          input.frames[window] = frame?.offsetBy(
            dx: screen.visible.minX - oldScreen.visible.minX,
            dy: screen.visible.minY - oldScreen.visible.minY)
        }
      }
      let key = LayoutKey(space: id, screen: screen.id)
      let pass = LayoutPass(
        space: space, screen: screen.id, layout: layout, state: moveState(key, config: config),
        input: input)
      move.add(pass, frames: frames, concealer: concealer)
    }
    guard
      let result = switchWindows(
        hiding: move.hide, showing: move.reveal, targets: move.targets, relocating: move.relocating,
        desktop: desktop)
    else { return refuse(.notPrepared, nil, desktop) }
    if let failure = result.failure { return refuse(.failed(failure), nil, desktop) }
    guard save(to: desktop) else {
      return undoMove(result, nil, desktop, relocating: move.relocating)
    }
    setup = next
    for pass in move.passes { commit(pass) }
    syncAttached(desktop: desktop)
    if let focus = model.focusTarget, move.targets[focus] != nil { desktop.activate(focus) }
    return .success(result)
  }
}
