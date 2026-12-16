import CoreGraphics

public struct LayoutKey: Hashable, Sendable {
  public let space: SpaceID
  public let screen: UInt32

  public init(space: SpaceID, screen: UInt32) {
    self.space = space
    self.screen = screen
  }
}

extension LayoutInput {
  public init(
    screen: ScreenArea, screens: [ScreenArea], config: Configuration, windows: [WindowID],
    floating: Set<WindowID>, minimums: [WindowID: CGSize], frames: [WindowID: CGRect]
  ) {
    self.init(
      bounds: screen.visible, reserved: screen.reserved(autoHide: config.barAutoHide),
      gap: CGFloat(config.innerGap), outerGap: CGFloat(config.outerGap), windows: windows,
      floating: floating, minimums: minimums, frames: frames, preferences: config.layouts)
    (displayLeft, displayRight) = screen.neighbours(in: screens)
  }
}

/// A proposed arrangement. Computing one never advances the live viewport or consumes a
/// pending float restoration. SpaceSession installs it only after the visibility switch.
public struct LayoutPass {
  let key: LayoutKey
  let state: SpaceLayoutState
  let members: [WindowID]
  let overflow: [WindowID]
  let followsFocus: Bool
  public let placed: [WindowFrame]
  public let raised: WindowID?

  public init(
    space: Space, screen: UInt32, layout: LayoutName, state: SpaceLayoutState, input: LayoutInput,
    adjust: (inout SpaceLayoutState, inout LayoutInput) -> Void = { _, _ in }
  ) {
    key = LayoutKey(space: space.id, screen: screen)
    members = input.windows
    var state = state
    var input = input
    state.select(layout)
    state.windowsChanged(input)
    state.focusChanged(to: space.lastFocus)
    adjust(&state, &input)
    state.restoreFrames(in: &input, members: space.windows)
    var arrangement = state.arrange(input, focus: space.lastFocus, recency: space.recency)
    state.follow(input, focus: space.lastFocus)
    self.state = state
    followsFocus =
      layout == .monocle || layout == .scrolling || state.maximized != nil
      || !arrangement.overflow.isEmpty
    if let focus = space.lastFocus, let i = arrangement.overflow.firstIndex(of: focus) {
      arrangement.overflow.remove(at: i)
      arrangement.floats.append(WindowFrame(focus, arrangement.workArea))
      arrangement.raised = focus
    }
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
        from: previous.scrollSizing.anchor, to: state.scrollSizing.anchor, order: members,
        screen: screen)
    else { return nil }
    let moves = placed.contains { tile in
      concealed[tile.window] != nil
        || (current[tile.window].map { !FrameApplier.same($0, tile.frame) } ?? false)
    }
    return moves || overflow.contains(where: { concealed[$0] == nil }) ? slide : nil
  }
}

extension SpaceSession {
  mutating func forgetLayout(_ window: WindowID, in space: SpaceID) {
    for key in layoutStates.keys where key.space == space { layoutStates[key]?.forget(window) }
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
    if let space = model.spaceID(containing: window) { forgetLayout(window, in: space) }
    overflowed.remove(window)
    concealer.forget(window)
    borrowed.removeAll { $0.tile == window }
  }

  public mutating func remove(_ window: WindowID) {
    forgetPlacement(window)
    model.remove(window)
  }

  /// A focus request supplies its pre-action snapshot. A normal reflow has no focus to
  /// roll back and may legitimately leave out a minimized or temporarily absent member.
  public mutating func place(
    _ pass: LayoutPass, rollback: ActionRollback? = nil, activate: Bool = false,
    desktop: some SpaceDesktop, apply: ([WindowID]) -> Void
  ) -> TransitionResult {
    let space = pass.key.space
    // Keep the entire home arrangement, including the borrowed tile and its neighbours.
    if reservesLayout(space) { return .success(SwitchReport()) }
    var hide = pass.overflow.filter(concealer.needsHide)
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
      case .success(false): continue
      case .failure(let cause): error = .frame(cause)
      case .success(true):
        switch desktop.client.isMinimized(id) {
        case .success(true): continue
        case .success(false): error = .unprepared
        case .failure(let cause): error = .frame(cause)
        }
      }
      let failure = SwitchFailure(window: id, step: .conceal, error: error, stranded: [id])
      return refuse(.failed(failure), rollback, desktop)
    }
    if let rollback {
      guard let focus = model.focusTarget, pass.placed.contains(where: { $0.window == focus })
      else {
        return refuse(.notPrepared, rollback, desktop)
      }
      // Selecting overflow on a hidden Space must not first show its old front window.
      if !isShown(space) {
        guard setup.show(space) else { return refuse(.noDisplay, rollback, desktop) }
        guard let plan = plan(screens: desktop.screens) else {
          return refuse(.noScreens, rollback, desktop)
        }
        if let failure = desktop.deferredHide(in: plan, rollback: rollback) {
          return refuse(failure, rollback, desktop)
        }
        hide += plan.conceal.filter {
          guard let old = model.spaceID(containing: $0) else { return false }
          return rollback.visible.values.contains(old)
        }
      }
    }
    var reveal: [WindowID] = []
    var targets: [WindowID: CGRect] = [:]
    for tile in pass.placed where concealer.concealed[tile.window] != nil {
      reveal.append(tile.window)
      targets[tile.window] = tile.frame
    }
    // A slide between visible columns still needs the pre-move hook.
    if hide.isEmpty, reveal.isEmpty,
      !desktop.willMove(hiding: [], showing: [], from: [], to: [])
    {
      return refuse(.notPrepared, rollback, desktop)
    }
    guard
      var switched = switchWindows(
        hiding: hide, showing: reveal, targets: targets, committed: rollback, desktop: desktop)
    else { return refuse(.notPrepared, rollback, desktop) }
    if let failure = switched.failure { return refuse(.failed(failure), rollback, desktop) }
    // A refused activation must undo the reveals before publishing the new history.
    if activate, let focus = model.focusTarget,
      concealer.concealed[focus] != nil || !desktop.activate(focus, after: rollback)
    {
      let failure = SwitchFailure(window: focus, step: .focus, error: .frame(.rejected))
      let rolledBack = concealer.rollback(&switched, failure, desktop.screens, desktop.client)
      desktop.moveFailed()
      return refuse(.failed(rolledBack), rollback, desktop)
    }

    commit(pass)
    apply(switched.revealed)
    if rollback != nil || !hide.isEmpty || !reveal.isEmpty { save(to: desktop) }
    return .success(switched)
  }

  mutating func commit(_ pass: LayoutPass) {
    let space = pass.key.space
    overflowed.subtract(pass.members)
    overflowed.formUnion(pass.overflow.filter { concealer.concealed[$0] != nil })
    layoutStates[pass.key] = pass.state
    placedFrames[space] = pass.placed.isEmpty ? nil : pass.placed
    reflows.arranged(space, pass.members)
    if pass.followsFocus { followsFocus.insert(space) } else { followsFocus.remove(space) }
  }
}
