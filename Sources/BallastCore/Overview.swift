import Foundation

/// A read-only picker snapshot. Membership comes from managed Spaces, not AX visibility.
public struct Overview: Equatable, Sendable {
  public struct Display: Identifiable, Equatable, Sendable {
    public let id: UInt32?
    public let title: String
    public fileprivate(set) var sections: [Section] = []
  }

  public struct Section: Identifiable, Equatable, Sendable {
    public var id: SpaceID { space.id }
    public let space: SpaceSummary
    /// In Space order. Use each window's full `label` for accessibility, not its nickname alone.
    public let windows: [WindowSummary]
  }

  public let displays: [Display]
  /// Keep the highlighted ID across refreshes, falling back to the first remaining match.
  public let selection: WindowID?

  public init(
    placement: DisplayPlacement?, spaces: [SpaceSummary], windows: [WindowSummary],
    query: String = "", excluding: WindowID? = nil, selection: WindowID? = nil
  ) {
    let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
    var matchingSpaces: Set<SpaceID> = []
    if !search.isEmpty {
      for space in spaces where space.name.localizedCaseInsensitiveContains(search) {
        matchingSpaces.insert(space.id)
      }
    }
    let matches = windows.lazy.filter { window in
      guard window.id != excluding else { return false }
      return search.isEmpty || matchingSpaces.contains(window.space)
        || window.app.localizedCaseInsensitiveContains(search)
        || window.title.localizedCaseInsensitiveContains(search)
        || window.name?.nickname?.localizedCaseInsensitiveContains(search) == true
    }
    let bySpace = Dictionary(grouping: matches, by: \.space)
    var displays: [Display] = []
    if let placement {
      for role in placement.setup.roles {
        guard let id = placement.displays[role] else { continue }
        displays.append(Display(id: id, title: placement.setup.title(of: role)))
      }
    }

    // During display changes, keep unmapped screens in first-Space order even while filtering.
    for space in spaces {
      let index = displays.firstIndex { $0.id == space.screen } ?? displays.count
      if index == displays.count {
        let title = space.screen.map { "Display \($0)" } ?? "Unassigned Display"
        displays.append(Display(id: space.screen, title: title))
      }
      if let members = bySpace[space.id] {
        displays[index].sections.append(Section(space: space, windows: members))
      }
    }
    displays.removeAll { $0.sections.isEmpty }
    self.displays = displays
    let rows = displays.lazy.flatMap(\.sections).flatMap(\.windows)
    if let selection, rows.contains(where: { $0.id == selection }) {
      self.selection = selection
    } else {
      self.selection = rows.first?.id
    }
  }
}
