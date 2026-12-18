import CoreGraphics

/// The worker retains value snapshots, never app or AX objects. Read live names, listing
/// and app visibility on every flush; picker eligibility and trouble also stay live.
package struct ObserverSummaries {
  package typealias Identity = (app: String, title: String, name: WindowName?, listed: Bool)

  package private(set) var windows: [WindowSummary] = []
  package private(set) var spaces: [SpaceSummary] = []
  private var previous: SpaceSession?
  private var screens: [ScreenArea] = []
  private var config: Configuration?
  private var minimums: [WindowID: CGSize] = [:]

  package init() {}

  package mutating func update(
    _ session: SpaceSession, screens: [ScreenArea], config: Configuration, working: WorkingLayouts,
    minimums: [WindowID: CGSize], identity: (WindowID) -> Identity, hidden: (Int32) -> Bool,
    built: (SpaceID, Int, Bool) -> Void = { _, _, _ in }
  ) {
    let current = session.model.spaces
    if spaces.count != current.count {
      previous = nil
      spaces.removeAll(keepingCapacity: true)
      windows.removeAll(keepingCapacity: true)
    }
    let sameGeometry = self.screens == screens && self.config == config
    let sameMinimums = self.minimums == minimums
    var offset = 0
    for (index, space) in current.enumerated() {
      let id = space.id
      let old = previous?.model.spaces[index]
      let summary = previous == nil ? nil : spaces[index]
      let screen = session.setup.current?.display(of: id)
      let resolved = session.setup.current?.resolution.spaces[id]
      let layout = resolved.map { working.layout(of: id, resolved: $0) } ?? .stack
      let shown = session.isShown(id)
      let focused = session.model.focusedSpace == id
      let state = session.layoutState(for: id)
      let sameSpace =
        old == space && summary?.shown == shown && summary?.layout == layout
        && summary?.screen == screen && previous?.layoutState(for: id) == state
        && previous?.placedFrames[id] == session.placedFrames[id]
      let sameTiles =
        sameSpace
        && space.windows.allSatisfy { window in
          previous?.concealer.concealed[window] == session.concealer.concealed[window]
            && previous?.anchors[window] == session.anchors[window]
            && (sameMinimums || self.minimums[window] == minimums[window])
        }
      let range = offset..<(offset + (old?.windows.count ?? 0))
      let marksOverflow = shown && layout != .monocle && layout != .scrolling
      func overflow(_ window: WindowID) -> Bool {
        marksOverflow && session.overflowed.contains(window)
          && session.concealer.concealed[window] != nil && !hidden(window.pid)
      }
      // Borrowed panes can change anchor capture and outcomes without a home layout pass.
      let reuseRows =
        sameTiles && session.borrowed.isEmpty && previous?.borrowed.isEmpty == true
        && previous?.anchorAreas[id] == session.anchorAreas[id]
        && windows[range].allSatisfy { row in
          let info = identity(row.id)
          return row.app == info.app && row.title == info.title && row.name == info.name
            && row.listed == info.listed && row.overflowed == overflow(row.id)
            && row.inLayout == session.reflows.included(row.id, in: id)
        }
      if !reuseRows {
        let focus = space.lastFocus
        let rows = space.windows.map { window in
          let info = identity(window)
          return WindowSummary(
            id: window, app: info.app, title: info.title, name: info.name, space: id,
            active: window == focus, listed: info.listed,
            concealed: session.concealer.concealed[window] != nil,
            floating: space.floating.contains(window), maximized: state?.maximized == window,
            overflowed: overflow(window), inLayout: session.reflows.included(window, in: id),
            stack: layout == .floating ? nil : space.stackGroup(containing: window),
            anchor: session.anchors[window], anchorOutcome: session.anchorOutcome(for: window),
            canCaptureAnchor: session.anchorSource(for: window, in: id) != nil)
        }
        windows.replaceSubrange(range, with: rows)
      }
      offset += space.windows.count
      let reusePreview = sameTiles && sameGeometry && summary?.focused == focused
      built(id, reuseRows ? 0 : space.windows.count, !reusePreview)
      if reusePreview { continue }
      let preview = Self.preview(
        space, in: session, shown: shown, layout: layout, screens: screens, config: config,
        minimums: minimums)
      let next = SpaceSummary(
        id: id, name: space.name, screen: screen, shown: shown, focused: focused, layout: layout,
        preview: preview)
      if summary == nil { spaces.append(next) } else { spaces[index] = next }
    }
    previous = session
    self.screens = screens
    self.config = config
    self.minimums = minimums
  }

  private static func preview(
    _ space: Space, in session: SpaceSession, shown: Bool, layout: LayoutName,
    screens: [ScreenArea], config: Configuration, minimums: [WindowID: CGSize]
  ) -> [WindowFrame] {
    guard !space.windows.isEmpty, let resolved = session.setup.current?.resolution.spaces[space.id],
      let display = session.setup.current?.placement.displays[resolved.role],
      let screen = screens.first(where: { $0.id == display })
    else { return [] }
    if shown {
      guard let placed = session.placedFrames[space.id] else { return [] }
      let work = LayoutGeometry.workArea(
        bounds: screen.visible, reserved: screen.reserved(autoHide: config.barAutoHide),
        gap: CGFloat(config.innerGap), outerGap: CGFloat(config.outerGap))
      var arrangement = Arrangement(workArea: work.area)
      arrangement.tiles = placed
      arrangement.raised = space.lastFocus
      return SpaceSummary.preview(arrangement, focus: space.lastFocus)
    }
    var frames: [WindowID: CGRect] = [:]
    let members = space.windows.filter { id in
      guard let frame = session.concealer.concealed[id]?.restore else { return false }
      frames[id] = frame
      return true
    }
    guard !members.isEmpty else { return [] }
    let input = LayoutInput(
      screen: screen, screens: screens, config: config, windows: members, floating: space.floating,
      minimums: minimums, frames: frames, anchors: session.anchors)
    var state = session.layoutState(for: space.id, resolved: resolved, config: config)
    state.select(layout)
    return state.preview(of: space, input: input)
  }
}
