import CoreGraphics

/// One tile at a time: the focused tiled window is centered and every other tiled
/// window waits in `overflow`, in Space order, until focus reaches it. Floating windows keep
/// their own frames.
public enum MonocleLayout {
  /// Shows `focus` when it is a tiled window of the Space, else the first tiled window in
  /// `recency` (most recently focused first), else the first in Space order. A focused float
  /// stays in front of the shown tile.
  public static func arrange(_ input: LayoutInput, focus: WindowID?, recency: [WindowID] = [])
    -> Arrangement
  {
    var input = input
    if !input.preferences.monocleUseGaps { input.outerGap = 0 }
    var result = LayoutGeometry.arrangement(floating: input).0
    let tiled = input.tiled
    let recent = (focus.map { [$0] } ?? []) + recency
    guard let shown = recent.first(where: tiled.contains) ?? tiled.first else { return result }
    let area = result.workArea
    let minimum = input.minimum(of: shown)
    let width = (area.width * CGFloat(input.preferences.monocleWidth) / 100).rounded()
    let height = (area.height * CGFloat(input.preferences.monocleHeight) / 100).rounded()
    let size = CGSize(
      width: min(area.width, max(width, minimum.width)),
      height: min(area.height, max(height, minimum.height)))
    let frame = LayoutGeometry.centered(size, in: area)
    result.tiles = [WindowFrame(shown, frame)]
    result.anchorOutcomes[shown] = input.anchors[shown]?.outcome(in: area.size, frame: frame)
    result.overflow = tiled.filter { $0 != shown }
    let floated = focus.flatMap { f in result.floats.contains { $0.window == f } ? f : nil }
    result.raised = floated ?? shown
    return result
  }

  /// The tiled window `offset` places after `focus` in Space order, wrapping at both ends
  /// (-1 is previous). With no tiled `focus`, forward starts at the first window and
  /// backward at the last.
  public static func step(from focus: WindowID?, by offset: Int, in tiled: [WindowID])
    -> WindowID?
  {
    guard !tiled.isEmpty else { return nil }
    guard let focus, let i = tiled.firstIndex(of: focus) else {
      return offset >= 0 ? tiled.first : tiled.last
    }
    let n = tiled.count
    return tiled[((i + offset) % n + n) % n]
  }
}

/// What one Space shows right now, beyond window order and focus (which `SpaceModel` owns).
/// Everything here lasts for the session: nothing writes to a saved mapping, so toggling
/// Monocle or maximizing never saves a layout.
public struct SpaceLayoutState: Equatable, Sendable {
  public private(set) var layout: LayoutName
  /// Stack's primary share of the width. Monocle and maximize leave it alone, so leaving
  /// them restores the same sizing.
  public private(set) var primaryRatio: CGFloat
  /// BSP divider ratios, kept the same way.
  public private(set) var bspSizing = BSPLayout.Sizing()
  /// Track boundaries and sizes, kept the same way.
  public private(set) var trackSizing = TrackLayout.Sizing()
  /// Scrolling column widths and focused column, kept the same way.
  public private(set) var scrollSizing = ScrollingLayout.Sizing()
  /// A window enlarged over the work area for now. Not a layout and never saved.
  public private(set) var maximized: WindowID?
  /// Logical frames floating windows had before they were maximized, kept until the first
  /// pass after the maximize ends puts them back. Session state, never saved.
  private var unmaximized: [WindowID: CGRect] = [:]
  /// The layout Monocle was toggled from; nil unless Monocle is a session choice.
  private var previous: LayoutName?

  public init(layout: LayoutName = .stack, primaryRatio: CGFloat = 0.5) {
    self.layout = layout
    self.primaryRatio = primaryRatio
  }

  mutating func reset(preferences: LayoutPreferences) {
    let frames = unmaximized
    self = SpaceLayoutState()
    applyPreferences(preferences, replacing: LayoutPreferences())
    unmaximized = frames
  }

  public var isMonocle: Bool { layout == .monocle }

  public mutating func setPrimaryRatio(_ ratio: CGFloat) { primaryRatio = ratio }

  public mutating func setBSPSizing(_ sizing: BSPLayout.Sizing) { bspSizing = sizing }

  public mutating func setTrackSizing(_ sizing: TrackLayout.Sizing) { trackSizing = sizing }

  public mutating func setScrollSizing(_ sizing: ScrollingLayout.Sizing) { scrollSizing = sizing }

  /// Call after each pass that arranged Scrolling (focus, windows or display changed), so
  /// the strip stays built around the column last shown when focus is on no tiled window.
  public mutating func follow(_ input: LayoutInput, focus: WindowID?) {
    scrollSizing = scrollSizing.scrolled(input, focus: focus)
  }

  /// Call after the Space's windows change, whatever layout shows, so Track boundaries
  /// follow closes and moves made while another layout was in use.
  public mutating func windowsChanged(_ input: LayoutInput) {
    trackSizing = trackSizing.matched(
      to: input.sizingTiles, groupSize: input.preferences.trackGroupSize)
  }

  /// A new display setup resolved this Space. It follows the setup's layout unless Monocle
  /// was toggled on in this session, which stays until toggled off.
  public mutating func setupChanged(_ resolved: ResolvedSpace) {
    if previous == nil { layout = resolved.layout }
  }

  /// Shows `layout` for this session, chosen directly. Every layout's sizing is kept, so
  /// coming back to one restores it. Choosing Monocle remembers the layout it came from, so
  /// toggling Monocle returns there; any other choice ends Monocle. A change ends maximize.
  public mutating func select(_ layout: LayoutName) {
    guard layout != self.layout else { return }
    maximized = nil
    previous = layout == .monocle ? self.layout : nil
    self.layout = layout
  }

  /// Enters Monocle from the current layout, or leaves it for the layout it came from
  /// (Stack when the setup assigned Monocle). Ends any maximize.
  public mutating func toggleMonocle() {
    maximized = nil
    if let back = previous {
      layout = back
      previous = nil
    } else if isMonocle {
      layout = .stack
    } else {
      previous = layout
      layout = .monocle
    }
  }

  /// Applies changed layout preferences to this session's state: only what a preference
  /// governs moves (Stack's split for `stackWidth`, Track's orientation for `trackRows`);
  /// manual sizing, Track groups, Scrolling widths and everything else stay. Scrolling's
  /// default width and the other options are read from `LayoutInput.preferences`.
  public mutating func applyPreferences(_ new: LayoutPreferences, replacing old: LayoutPreferences)
  {
    if new.stackWidth != old.stackWidth { primaryRatio = CGFloat(new.stackWidth) / 100 }
    if new.trackRows != old.trackRows { trackSizing.orientation = new.trackRows ? .rows : .columns }
  }

  /// Enlarges `window` over the work area, or restores it when it is already maximized.
  /// `frame` is the window's logical frame now (the animation's destination, not an
  /// intermediate frame); a floating window gets it back once the maximize ends.
  /// Monocle already shows one tile at a time, so it ignores this.
  public mutating func toggleMaximize(_ window: WindowID, frame: CGRect? = nil) {
    guard !isMonocle else { return }
    maximized = maximized == window ? nil : window
    if maximized == window { unmaximized[window] = frame }
  }

  public func hasRestoreFrame(_ window: WindowID) -> Bool { unmaximized[window] != nil }

  /// An exchange puts `window` in the slot `old` held, so Track sizing and groups stay put
  /// instead of being rebuilt as if `old` closed and `window` were new.
  mutating func exchange(_ old: WindowID, for window: WindowID) {
    trackSizing.replace(old, with: window)
  }

  /// A confirmed close can precede reuse of the same window number without a layout pass.
  mutating func forget(_ window: WindowID) {
    if maximized == window { maximized = nil }
    unmaximized[window] = nil
    forgetTileSizing(window)
  }

  mutating func forgetTileSizing(_ window: WindowID) {
    trackSizing.forget(window)
    scrollSizing.forget(window)
  }

  /// Membership outlasts eligibility: a minimized or unlisted float still owns its frame.
  /// Once eligible again, `arrange` keeps the restored frame reachable on today's work area.
  public mutating func restoreFrames(in input: inout LayoutInput, members: [WindowID]) {
    if let window = maximized, !members.contains(window) { maximized = nil }
    for (window, frame) in unmaximized {
      guard members.contains(window), input.floating.contains(window) || layout == .floating else {
        unmaximized[window] = nil
        continue
      }
      guard window != maximized, input.windows.contains(window) else { continue }
      input.frames[window] = frame
      unmaximized[window] = nil
    }
  }

  /// Grows `window` by `delta` points along `axis` (`.columns` is width; negative shrinks),
  /// keeping every window at or above its minimum. A floating window, or any window in
  /// Floating, changes its own frame in `input`, kept between its minimum and the work area.
  /// A tiled one moves the current layout's dividers: Stack's primary split (width only),
  /// BSP, Track and Scrolling (width only). Monocle and Grid keep no sizing to change.
  /// `edge` is the side a drag moved, which BSP and Track move instead of choosing.
  /// Returns whether anything changed.
  @discardableResult
  public mutating func resize(
    _ window: WindowID, axis: GridLayout.Axis, by delta: CGFloat, edge: ResizeEdge? = nil,
    in input: inout LayoutInput
  ) -> Bool {
    let member = window
    let window = input.tileID(for: member)
    guard delta.isFinite, delta.rounded() != 0, input.windows.contains(window) else { return false }
    if input.floating.contains(window) || layout == .floating {
      let area = LayoutGeometry.workArea(
        bounds: input.bounds, reserved: input.reserved, gap: input.gap,
        outerGap: isMonocle && !input.preferences.monocleUseGaps ? 0 : input.outerGap
      ).area
      let before = LayoutGeometry.reachable(
        input.frames[window], in: area, minimum: input.minimum(of: window),
        preferences: input.preferences)
      let after = LayoutGeometry.resized(
        before, axis: axis, by: delta, minimum: input.minimum(of: window), in: area)
      input.frames[window] = after
      return after != before
    }
    guard maximized == nil else { return false }
    var change: (before: CGFloat, fraction: CGFloat)?
    switch layout {
    case .stack where axis == .columns: change = resizeStack(window, by: delta, input)
    case .bsp:
      bspSizing = BSPLayout.resize(
        bspSizing, input, window: window, axis: axis, by: delta, edge: edge
      ) { change = ($0, $1) }
    case .track:
      trackSizing = TrackLayout.resize(
        trackSizing, input, window: window, axis: axis, by: delta, edge: edge
      ) { change = ($0, $1) }
    case .scrolling where axis == .columns:
      scrollSizing = ScrollingLayout.resize(scrollSizing, input, window: window, by: delta) {
        change = ($0, $1)
      }
    default: break
    }
    guard let change else { return false }
    if input.anchors[window] != nil {
      input.resize = AnchorResize(
        window: member, axis: axis, before: change.before, fraction: change.fraction)
    }
    return true
  }

  /// Moves Stack's split so `window` (the primary, or one in the column) grows by `delta`,
  /// clamped so the primary and the column keep their minimum widths.
  private mutating func resizeStack(_ window: WindowID, by delta: CGFloat, _ input: LayoutInput)
    -> (before: CGFloat, fraction: CGFloat)?
  {
    let arrangement = StackLayout.arrange(input, primaryRatio: primaryRatio)
    let tiles = arrangement.tiles
    guard tiles.count > 1, let i = tiles.firstIndex(where: { $0.window == window }) else {
      return nil
    }
    let primary = tiles[0].frame.width
    let total = primary + tiles[1].frame.width
    let columnMinimum = tiles.dropFirst().map { input.minimum(of: $0.window).width }.max()!
    let lower = min(input.minimum(of: tiles[0].window).width, primary)
    let upper = max(total - columnMinimum, primary)
    let width = min(max(primary + (i == 0 ? delta : -delta).rounded(), lower), upper)
    guard width != primary else { return nil }
    primaryRatio = width / total
    return (tiles[i].frame.width, (i == 0 ? width : total - width) / arrangement.workArea.width)
  }

  /// Call whenever a window gains focus: focusing a different window ends the maximize.
  public mutating func focusChanged(to window: WindowID?) {
    if maximized != window { maximized = nil }
  }

  /// Live passes and previews use the same tile order, minimums and focus history.
  public mutating func arrange(
    _ input: LayoutInput, in space: Space, focus: WindowID?,
    onResize: (WindowID, WindowAnchor, GridLayout.Axis, CGFloat) -> Void = { _, _, _, _ in },
    adjust: (inout SpaceLayoutState, inout LayoutInput) -> Void = { _, _ in }
  ) -> Arrangement {
    var members = input
    var input = input
    let suspended = layout == .floating && !space.stackGroups.isEmpty
    let selected = suspended ? [:] : input.project(space.stackGroups)
    if suspended {
      // Floating suspends the stack slots, but an individual float still leaves its tile.
      for window in space.floating { forgetTileSizing(window) }
    } else {
      if members.windows.count != space.windows.count {
        input.sizingOrder =
          selected.isEmpty ? space.windows : space.windows.filter { input.tileID(for: $0) == $0 }
      }
      windowsChanged(input)
      if let window = maximized, let active = selected[input.tileID(for: window)] {
        maximized = active
      }
    }
    focusChanged(to: focus)
    input.resize = nil
    adjust(&self, &input)
    if let resize = input.resize, let old = members.anchors[resize.window] {
      let window = resize.window
      let tile = input.tileID(for: window)
      let updated = resize.applying(to: old)
      if updated != old, (selected[tile] ?? tile) == window {
        members.anchors[window] = updated
        if let group = space.stackGroup(containing: window) {
          input.anchors[tile] = members.anchor(for: group.members)
        } else {
          input.anchors[tile] = updated
        }
        onResize(window, updated, resize.axis, resize.before)
      }
    }
    restoreFrames(in: &input, members: space.windows)
    let tile = focus.map(input.tileID(for:))
    let recent =
      isMonocle && !selected.isEmpty ? space.recency.map(input.tileID(for:)) : space.recency
    var result = arrange(input, focus: tile, recency: recent)
    if !suspended { follow(input, focus: tile) }
    result.showSelections(selected, groups: space.stackGroups, anchors: members.anchors)
    return result
  }

  /// Places the Space's windows with the current layout. `recency` is the Space's members,
  /// most recently focused first; Monocle falls back through it when `focus` is not a tile.
  public func arrange(_ input: LayoutInput, focus: WindowID?, recency: [WindowID] = [])
    -> Arrangement
  {
    var result: Arrangement
    switch layout {
    case .monocle: return MonocleLayout.arrange(input, focus: focus, recency: recency)
    case .floating: result = FloatingLayout.arrange(input)
    case .grid: result = GridLayout.arrange(input)
    case .bsp: result = BSPLayout.arrange(input, sizing: bspSizing)
    case .track: result = TrackLayout.arrange(input, sizing: trackSizing)
    case .scrolling: result = ScrollingLayout.arrange(input, sizing: scrollSizing, focus: focus)
    default: result = StackLayout.arrange(input, primaryRatio: primaryRatio)
    }
    guard let window = maximized.map(input.tileID(for:)), input.windows.contains(window) else {
      return result
    }
    let area = result.workArea
    let enlarge = { (frames: [WindowFrame]) in
      frames.map { $0.window == window ? WindowFrame(window, area) : $0 }
    }
    result.tiles = enlarge(result.tiles)
    result.floats = enlarge(result.floats)
    result.anchorOutcomes[window] = input.anchors[window]?.outcome(in: area.size, frame: area)
    result.raised = window
    return result
  }
}
