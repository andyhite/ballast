import CoreGraphics

extension SpaceSession {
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
        concealed: Set(concealer.concealed.keys))
    else { return .failure(.noScreens) }

    var hide = plan.conceal.filter(desktop.isConcealable)
    var reveal: [WindowID] = []
    var targets: [WindowID: CGRect] = [:]
    var relocating: [WindowFrame] = []
    var passes: [LayoutPass] = []
    for destination in plan.targets {
      let id = destination.space
      let screen = destination.screen
      guard !isShown(id) || setup.current?.display(of: id) != screen.id,
        let space = model.space(id), let resolved = arrangement.resolution.spaces[id]
      else { continue }
      var frames: [WindowID: CGRect] = [:]
      for window in space.windows where desktop.isConcealable(window) {
        if let hidden = concealer.concealed[window] {
          if isRevealable(window, appHidden: desktop.isAppHidden) {
            frames[window] = hidden.restore
          }
        } else {
          guard case .success(let minimized) = desktop.client.isMinimized(window) else {
            return .failure(.notPrepared)
          }
          if minimized { continue }
          guard case .success(let frame) = desktop.client.frame(of: window) else {
            return .failure(.notPrepared)
          }
          frames[window] = frame
        }
      }
      let layout = working.layout(of: id, resolved: resolved)
      var input = LayoutInput(
        screen: screen, screens: desktop.screens, config: config,
        windows: space.windows.filter { frames[$0] != nil }, floating: space.floating,
        minimums: minimums, frames: frames)
      let oldScreen = desktop.screens.first { $0.id == setup.current?.display(of: id) }
      if let oldScreen, oldScreen.id != screen.id {
        for window in input.windows where layout == .floating || space.floating.contains(window) {
          let frame = desktop.destination(of: window) ?? frames[window]
          input.frames[window] = frame?.offsetBy(
            dx: screen.visible.minX - oldScreen.visible.minX,
            dy: screen.visible.minY - oldScreen.visible.minY)
        }
      }
      var state = SpaceLayoutState()
      state.applyPreferences(config.layouts, replacing: LayoutPreferences())
      let key = LayoutKey(space: id, screen: screen.id)
      let pass = LayoutPass(
        space: space, screen: screen.id, layout: layout, state: layoutStates[key] ?? state,
        input: input)
      passes.append(pass)
      hide += pass.overflow.filter { concealer.concealed[$0] == nil }
      for tile in pass.placed {
        targets[tile.window] = tile.frame.integral
        if concealer.concealed[tile.window] != nil {
          reveal.append(tile.window)
        } else if let frame = frames[tile.window] {
          relocating.append(WindowFrame(tile.window, frame))
        }
      }
    }
    guard
      let result = switchWindows(
        hiding: hide, showing: reveal, targets: targets, relocating: relocating, desktop: desktop)
    else { return refuse(.notPrepared, nil, desktop) }
    if let failure = result.failure { return refuse(.failed(failure), nil, desktop) }
    setup = next
    for pass in passes { commit(pass) }
    save(to: desktop)
    if let focus = model.focusTarget, targets[focus] != nil { desktop.activate(focus) }
    return .success(result)
  }
}
