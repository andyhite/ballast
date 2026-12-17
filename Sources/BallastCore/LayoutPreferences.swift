import Foundation

/// Per-layout settings. Every field is optional in the file; an absent one keeps its default.
public struct LayoutPreferences: Codable, Equatable, Sendable {
  public enum Split: String, Codable, Sendable, CaseIterable { case automatic, columns, rows }

  public static let stackWidthRange = 20...80
  public static let monocleSizeRange = 20...100
  public static let gridColumnsRange = 0...8
  public static let scrollingWidthRange = 20...100
  public static let trackGroupSizeRange = 1...6
  public static let bspRatioRange = 20...80

  /// Stack master width, percent of the work area.
  public var stackWidth = 50
  public var stackPrimaryRight = false
  /// Keep whole floating windows inside the work area, not just their title bar.
  public var floatingKeepInside = false
  /// Center floating windows that need moving back on screen.
  public var floatingCenterOnRecovery = false
  /// Monocle honours the outer gap; false ignores it but still keeps reserved bars.
  public var monocleUseGaps = true
  public var monocleWidth = 100
  public var monocleHeight = 100
  public var bspFirstSplit = Split.automatic
  /// BSP share for the first side of every divider not moved by hand, percent.
  public var bspRatio = 50
  /// 0 is automatic; 1...8 is the preferred column count.
  public var gridColumns = 0
  public var gridStretchLastRow = true
  /// Track as horizontally stacked rows instead of vertical columns.
  public var trackRows = false
  /// Track windows per automatic group, 1...6.
  public var trackGroupSize = 1
  /// Scrolling window width, percent of the work area.
  public var scrollingWidth = 50
  /// Scrolling puts the focused column at the left edge with a strip of the next one beside
  /// it, instead of centring it between strips of both neighbours.
  public var scrollingFocusFirst = false
  /// Scrolling centres the visible columns in any unused width.
  public var scrollingCenter = false

  public init() {}

  public mutating func reset(_ layout: LayoutName) {
    let defaults = LayoutPreferences()
    switch layout {
    case .stack:
      stackWidth = defaults.stackWidth
      stackPrimaryRight = defaults.stackPrimaryRight
    case .floating:
      floatingKeepInside = defaults.floatingKeepInside
      floatingCenterOnRecovery = defaults.floatingCenterOnRecovery
    case .monocle:
      monocleUseGaps = defaults.monocleUseGaps
      monocleWidth = defaults.monocleWidth
      monocleHeight = defaults.monocleHeight
    case .bsp:
      bspFirstSplit = defaults.bspFirstSplit
      bspRatio = defaults.bspRatio
    case .grid:
      gridColumns = defaults.gridColumns
      gridStretchLastRow = defaults.gridStretchLastRow
    case .track:
      trackRows = defaults.trackRows
      trackGroupSize = defaults.trackGroupSize
    case .scrolling:
      scrollingWidth = defaults.scrollingWidth
      scrollingFocusFirst = defaults.scrollingFocusFirst
      scrollingCenter = defaults.scrollingCenter
    default: break
    }
  }

  static func recognizes(_ key: String) -> Bool { CodingKeys(stringValue: key) != nil }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    stackWidth = try c.decodeIfPresent(Int.self, forKey: .stackWidth) ?? stackWidth
    stackPrimaryRight =
      try c.decodeIfPresent(Bool.self, forKey: .stackPrimaryRight) ?? stackPrimaryRight
    floatingKeepInside =
      try c.decodeIfPresent(Bool.self, forKey: .floatingKeepInside) ?? floatingKeepInside
    floatingCenterOnRecovery =
      try c.decodeIfPresent(Bool.self, forKey: .floatingCenterOnRecovery)
      ?? floatingCenterOnRecovery
    monocleUseGaps = try c.decodeIfPresent(Bool.self, forKey: .monocleUseGaps) ?? monocleUseGaps
    monocleWidth = try c.decodeIfPresent(Int.self, forKey: .monocleWidth) ?? monocleWidth
    monocleHeight = try c.decodeIfPresent(Int.self, forKey: .monocleHeight) ?? monocleHeight
    bspFirstSplit = try c.decodeIfPresent(Split.self, forKey: .bspFirstSplit) ?? bspFirstSplit
    bspRatio = try c.decodeIfPresent(Int.self, forKey: .bspRatio) ?? bspRatio
    gridColumns = try c.decodeIfPresent(Int.self, forKey: .gridColumns) ?? gridColumns
    gridStretchLastRow =
      try c.decodeIfPresent(Bool.self, forKey: .gridStretchLastRow) ?? gridStretchLastRow
    trackRows = try c.decodeIfPresent(Bool.self, forKey: .trackRows) ?? trackRows
    scrollingWidth = try c.decodeIfPresent(Int.self, forKey: .scrollingWidth) ?? scrollingWidth
    trackGroupSize = try c.decodeIfPresent(Int.self, forKey: .trackGroupSize) ?? trackGroupSize
    scrollingFocusFirst =
      try c.decodeIfPresent(Bool.self, forKey: .scrollingFocusFirst) ?? scrollingFocusFirst
    scrollingCenter = try c.decodeIfPresent(Bool.self, forKey: .scrollingCenter) ?? scrollingCenter
  }
}
