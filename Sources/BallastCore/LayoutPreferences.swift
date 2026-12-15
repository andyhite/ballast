import Foundation

/// Per-layout settings. Every field is optional in the file; an absent one keeps its default.
public struct LayoutPreferences: Codable, Equatable, Sendable {
  public enum Split: String, Codable, Sendable, CaseIterable { case automatic, columns, rows }

  public static let stackWidthRange = 20...80
  public static let gridColumnsRange = 0...8
  public static let scrollingWidthRange = 20...100

  /// Stack master width, percent of the work area.
  public var stackWidth = 50
  /// Keep whole floating windows inside the work area, not just their title bar.
  public var floatingKeepInside = false
  /// Monocle honours the outer gap; false ignores it but still keeps reserved bars.
  public var monocleUseGaps = true
  public var bspFirstSplit = Split.automatic
  /// 0 is automatic; 1...8 is the preferred column count.
  public var gridColumns = 0
  /// Track as horizontally stacked rows instead of vertical columns.
  public var trackRows = false
  /// Scrolling window width, percent of the work area.
  public var scrollingWidth = 50

  public init() {}

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    stackWidth = try c.decodeIfPresent(Int.self, forKey: .stackWidth) ?? stackWidth
    floatingKeepInside =
      try c.decodeIfPresent(Bool.self, forKey: .floatingKeepInside) ?? floatingKeepInside
    monocleUseGaps = try c.decodeIfPresent(Bool.self, forKey: .monocleUseGaps) ?? monocleUseGaps
    bspFirstSplit = try c.decodeIfPresent(Split.self, forKey: .bspFirstSplit) ?? bspFirstSplit
    gridColumns = try c.decodeIfPresent(Int.self, forKey: .gridColumns) ?? gridColumns
    trackRows = try c.decodeIfPresent(Bool.self, forKey: .trackRows) ?? trackRows
    scrollingWidth = try c.decodeIfPresent(Int.self, forKey: .scrollingWidth) ?? scrollingWidth
  }
}
