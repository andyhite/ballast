import CoreGraphics

/// One tracked window, for the menu and the bars.
public struct WindowSummary: Sendable, Identifiable, Equatable {
  public let id: WindowID
  public let app: String
  /// The window's title; empty when it has none.
  public let title: String
  public let name: WindowName?

  public var originalLabel: String { title.isEmpty ? app : "\(app) — \(title)" }
  public var label: String { name?.nickname.map { "\($0) — \(originalLabel)" } ?? originalLabel }

  /// Bound native menu widths without losing the end of a title or a duplicate suffix.
  public static func menuText(_ text: String) -> String {
    guard text.dropFirst(64).isEmpty else {
      return "\(text.prefix(42))…\(text.suffix(21))"
    }
    return text
  }

  public let space: SpaceID
  /// Its Space's focus target.
  public let active: Bool
  public let listed: Bool
  public let concealed: Bool
  /// Floated by choice: not tiled by the layout.
  public let floating: Bool
  /// Enlarged over the work area for now.
  public let maximized: Bool
  /// Pushed off screen by the layout's size overflow, and not the focus target (which shows
  /// over the work area anyway).
  public let overflowed: Bool
  /// Includes parked tiles, but not user-minimized or otherwise excluded windows.
  public let inLayout: Bool
  public let stack: StackGroup?
  public let anchor: WindowAnchor?
  public let anchorOutcome: WindowAnchor.Outcome?
  public let canCaptureAnchor: Bool

  public var stackDescription: String? {
    guard let stack, let index = stack.members.firstIndex(of: id) else { return nil }
    let selected = stack.active == id ? ", selected" : ""
    return "Stack Group, \(index + 1) of \(stack.members.count)\(selected)"
  }

  public init(
    id: WindowID, app: String, title: String = "", name: WindowName? = nil,
    space: SpaceID, active: Bool = false,
    listed: Bool = true, concealed: Bool = false, floating: Bool = false, maximized: Bool = false,
    overflowed: Bool = false, inLayout: Bool = true, stack: StackGroup? = nil,
    anchor: WindowAnchor? = nil, anchorOutcome: WindowAnchor.Outcome? = nil,
    canCaptureAnchor: Bool = false
  ) {
    self.id = id
    self.app = app
    self.title = title
    self.name = name
    self.space = space
    self.active = active
    self.listed = listed
    self.concealed = concealed
    self.floating = floating
    self.maximized = maximized
    self.overflowed = overflowed
    self.inLayout = inLayout
    self.stack = stack
    self.anchor = anchor
    self.anchorOutcome = anchorOutcome
    self.canCaptureAnchor = canCaptureAnchor
  }
}

/// One Space, for the menu and the bars.
public struct SpaceSummary: Sendable, Identifiable, Equatable {
  public let id: SpaceID
  public let name: String
  /// The display the current setup assigns it to.
  public let screen: UInt32?
  /// A display shows it.
  public let shown: Bool
  /// The focused Space: where new windows go and the Layout menu applies.
  public let focused: Bool
  public let layout: LayoutName
  /// Where the layout puts the Space's windows, back to front, in 0...1 of its work area
  /// from the top-left. Empty when the Space has nothing placed.
  public let preview: [WindowFrame]

  public init(
    id: SpaceID, name: String, screen: UInt32?, shown: Bool, focused: Bool, layout: LayoutName,
    preview: [WindowFrame] = []
  ) {
    self.id = id
    self.name = name
    self.screen = screen
    self.shown = shown
    self.focused = focused
    self.layout = layout
    self.preview = preview
  }

  /// The arrangement as a miniature. Overflow windows are off screen and left out, except
  /// `focus`, which shows over the work area as it does on the display. Floats and the
  /// raised window go last (in front). Frames are clipped to the work area; windows that
  /// end up with no area are dropped.
  public static func preview(_ arrangement: Arrangement, focus: WindowID?) -> [WindowFrame] {
    SpacePreview(arrangement, focus: focus).normalized
  }
}

/// Keep the clipped layout edges intact for hit testing. Normalize only for drawing.
struct SpacePreview: Sendable {
  let area: CGRect
  let frames: [WindowFrame]

  init(_ arrangement: Arrangement, focus: WindowID?) {
    area = arrangement.workArea
    var placed = arrangement.tiles + arrangement.floats
    if let focus, arrangement.overflow.contains(focus) {
      placed.append(WindowFrame(focus, area))
    }
    if let raised = arrangement.raised, let i = placed.firstIndex(where: { $0.window == raised }) {
      placed.append(placed.remove(at: i))
    }
    for i in placed.indices where !area.contains(placed[i].frame) {
      placed[i] = WindowFrame(placed[i].window, placed[i].frame.intersection(area))
    }
    placed.removeAll { $0.frame.isEmpty }
    frames = placed
  }

  var normalized: [WindowFrame] {
    frames.map { tile in
      let r = tile.frame
      return WindowFrame(
        tile.window,
        CGRect(
          x: (r.minX - area.minX) / area.width, y: (r.minY - area.minY) / area.height,
          width: r.width / area.width, height: r.height / area.height))
    }
  }
}

/// A window with a label that tells it apart from its app's other windows in the same Space.
public struct BarWindow: Sendable, Identifiable, Equatable {
  public let window: WindowSummary
  public let label: String

  public var id: WindowID { window.id }
}

/// One app's windows within a Space, in Space order.
public struct AppGroup: Sendable, Identifiable, Equatable {
  public let pid: Int32
  public let app: String
  public let windows: [BarWindow]

  public var id: Int32 { pid }
}

/// One Space as its display's Space Bar shows it.
public struct SpaceBarEntry: Sendable, Identifiable, Equatable {
  public let space: SpaceSummary
  /// Apps in the order their first window appears in the Space.
  public let apps: [AppGroup]

  public var id: SpaceID { space.id }

  /// What VoiceOver reads after the name: the apps and their window counts, or that it is empty.
  public var contents: String {
    guard !apps.isEmpty else { return "No windows" }
    return apps.map { group in
      let count = group.windows.count
      let summary = count == 1 ? group.app : "\(group.app), \(count) windows"
      let named = group.windows.compactMap { $0.window.name?.nickname == nil ? nil : $0.label }
      return named.isEmpty ? summary : "\(summary): \(named.joined(separator: ", "))"
    }.joined(separator: "; ")
  }
}

public enum SpaceBar {
  /// The Spaces assigned to `screen`, in global order, each with its windows. Empty Spaces stay.
  public static func entries(
    for screen: UInt32, spaces: [SpaceSummary], windows: [WindowSummary]
  ) -> [SpaceBarEntry] {
    entries(spaces: spaces.filter { $0.screen == screen }, windows: windows)
  }

  /// Every given Space, in the given order, each with its windows. Empty Spaces stay.
  public static func entries(spaces: [SpaceSummary], windows: [WindowSummary])
    -> [SpaceBarEntry]
  {
    let bySpace = Dictionary(grouping: windows, by: \.space)
    return spaces.map { space in
      // Number across the whole Space, as every other menu does, then group by app.
      var groups: [(pid: Int32, windows: [BarWindow])] = []
      for item in labeled(bySpace[space.id] ?? []) {
        if let i = groups.firstIndex(where: { $0.pid == item.window.id.pid }) {
          groups[i].windows.append(item)
        } else {
          groups.append((item.window.id.pid, [item]))
        }
      }
      return SpaceBarEntry(
        space: space,
        apps: groups.map {
          AppGroup(pid: $0.pid, app: $0.windows[0].window.app, windows: $0.windows)
        })
    }
  }

  /// Include the app and original title even when the window has a nickname.
  package static func labeled(_ windows: [WindowSummary]) -> [BarWindow] {
    zip(windows, numbered(windows.map(\.label))).map { BarWindow(window: $0, label: $1) }
  }

  /// The one repeat numbering every bar and menu uses: each label that repeats gets
  /// " (n)" counting from 1 in the given order, skipping a number that would spell another
  /// window's own label. Labels that appear once stay bare, so the result has no duplicates.
  public static func numbered(_ bases: [String]) -> [String] {
    let counts = bases.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
    var seen: [String: Int] = [:]
    return bases.map { base in
      guard counts[base] != 1 else { return base }
      var label: String
      repeat {
        seen[base, default: 0] += 1
        label = "\(base) (\(seen[base]!))"
      } while counts[label] != nil
      return label
    }
  }
}
