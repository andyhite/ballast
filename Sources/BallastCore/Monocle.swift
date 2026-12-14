import CoreGraphics

/// One tile at a time: the focused tiled window fills the work area and every other tiled
/// window waits in `overflow`, in Space order, until focus reaches it. Floating windows keep
/// their own frames.
public enum MonocleLayout {
  /// `focus` is shown when it is a tiled window of the Space, else the first tiled window.
  public static func arrange(_ input: LayoutInput, focus: WindowID?) -> Arrangement {
    var result = LayoutGeometry.arrangement(floating: input).0
    let tiled = input.tiled
    guard let shown = focus.flatMap({ tiled.contains($0) ? $0 : nil }) ?? tiled.first else {
      return result
    }
    result.tiles = [WindowFrame(shown, result.workArea)]
    result.overflow = tiled.filter { $0 != shown }
    result.raised = shown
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
  /// Scrolling column widths and viewport, kept the same way.
  public private(set) var scrollSizing = ScrollingLayout.Sizing()
  /// A window enlarged over the work area for now. Not a layout and never saved.
  public private(set) var maximized: WindowID?
  /// The layout Monocle was toggled from; nil unless Monocle is a session choice.
  private var previous: LayoutName?

  public init(layout: LayoutName = .stack, primaryRatio: CGFloat = 0.5) {
    self.layout = layout
    self.primaryRatio = primaryRatio
  }

  public var isMonocle: Bool { layout == .monocle }

  public mutating func setPrimaryRatio(_ ratio: CGFloat) { primaryRatio = ratio }

  public mutating func setBSPSizing(_ sizing: BSPLayout.Sizing) { bspSizing = sizing }

  public mutating func setTrackSizing(_ sizing: TrackLayout.Sizing) { trackSizing = sizing }

  public mutating func setScrollSizing(_ sizing: ScrollingLayout.Sizing) { scrollSizing = sizing }

  /// Call after each pass that arranged Scrolling (focus, windows or display changed), so
  /// the viewport stays where it was shown and the next focus moves it only as far as needed.
  public mutating func follow(_ input: LayoutInput, focus: WindowID?) {
    scrollSizing = scrollSizing.scrolled(input, focus: focus)
  }

  /// Call after the Space's windows change, whatever layout shows, so Track boundaries
  /// follow closes and moves made while another layout was in use.
  public mutating func windowsChanged(_ input: LayoutInput) {
    trackSizing = trackSizing.matched(to: input.tiled)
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

  /// Enlarges `window` over the work area, or restores it when it is already maximized.
  /// Monocle already shows one window full size, so it ignores this.
  public mutating func toggleMaximize(_ window: WindowID) {
    guard !isMonocle else { return }
    maximized = maximized == window ? nil : window
  }

  /// Call whenever a window gains focus: focusing a different window ends the maximize.
  public mutating func focusChanged(to window: WindowID?) {
    if maximized != window { maximized = nil }
  }

  /// Places the Space's windows with the current layout.
  public func arrange(_ input: LayoutInput, focus: WindowID?) -> Arrangement {
    var result: Arrangement
    switch layout {
    case .monocle: return MonocleLayout.arrange(input, focus: focus)
    case .floating: result = FloatingLayout.arrange(input)
    case .grid: result = GridLayout.arrange(input)
    case .bsp: result = BSPLayout.arrange(input, sizing: bspSizing)
    case .track: result = TrackLayout.arrange(input, sizing: trackSizing)
    case .scrolling: result = ScrollingLayout.arrange(input, sizing: scrollSizing, focus: focus)
    default: result = StackLayout.arrange(input, primaryRatio: primaryRatio)
    }
    guard let window = maximized, input.windows.contains(window) else { return result }
    let area = result.workArea
    let enlarge = { (frames: [WindowFrame]) in
      frames.map { $0.window == window ? WindowFrame(window, area) : $0 }
    }
    result.tiles = enlarge(result.tiles)
    result.floats = enlarge(result.floats)
    result.raised = window
    return result
  }
}
