import CryptoKit
import Darwin
import Foundation

/// The user's Ballast configuration: one human-editable, versioned JSON file.
/// Holds only user intent; live window identity, focus and sizing never appear here.
public struct Configuration: Codable, Equatable, Sendable {
  /// The file format's schema version, independent of Ballast's app version: bumped only when
  /// the shape of config.json changes so that an older Ballast would misread it. Formats read:
  /// unversioned legacy files (no `version` key, read with format 1's shape) and format 1.
  /// Every write is the current format.
  public static let currentVersion = 1

  public var version: Int
  /// Global Spaces in order. IDs persist across launches and are never reused.
  public var spaces: [SpaceEntry]
  public var setups: [SetupEntry]
  public var shortcuts: [Shortcut]
  public var appRules: [AppRule]
  /// The ID the next added Space gets. Written once a Space is added or removed, so an ID is
  /// never handed out twice, even after the highest one is deleted. `UInt64.max` is never
  /// handed out: here it means every ID is used.
  public var nextSpaceID: UInt64?
  /// Points between neighbouring tiled windows, `gapRange`. Absent in older files: `defaultGap`.
  public var innerGap: Int
  /// Points between tiled windows and the screen edge, `gapRange`. Absent in older files.
  public var outerGap: Int
  /// Active window border colour as `#RRGGBB`; nil follows the system accent.
  public var borderColor: String?
  /// Active window border thickness in points, `borderWidthRange`.
  public var borderWidth: Int = defaultBorderWidth
  /// Opt in to in-memory window snapshots for Space animations and picker previews.
  public var windowSnapshots = false
  /// Where the Space Bar and App Bar sit on each display; global across setups.
  public var barPlacement = BarPlacement.centered
  /// Hide both bars until the pointer reaches their screen edge.
  public var barAutoHide = false
  /// Smoked glass tint of both bars in percent, `barTintRange`.
  public var barTint: Int = defaultBarTint
  /// Bar tint colour: nil follows the appearance (black in Dark Mode, white in Light Mode),
  /// `accentTint` follows the system accent, otherwise `#RRGGBB`. `barTint` is its strength.
  public var barTintColor: String?
  public var layouts = LayoutPreferences()
  /// Layouts Cycle Layout visits, in order. Absent: every layout in `LayoutName.all` order.
  /// Never empty or repeating once written; direct shortcuts still reach every layout.
  public var cycleLayouts: [String]?

  package func changesWorkArea(from prior: Configuration) -> Bool {
    innerGap != prior.innerGap || outerGap != prior.outerGap || barAutoHide != prior.barAutoHide
  }

  public static let gapRange = 0...64
  public static let defaultGap = 8
  public static let borderWidthRange = 1...8
  public static let defaultBorderWidth = 2
  public static let barTintRange = 0...60
  public static let defaultBarTint = 25
  public static let accentTint = "accent"
  private static let maxSpaces = 128
  private static let maxShortcuts = 512
  private static let maxAppRules = 1024

  public init(
    spaces: [SpaceEntry], setups: [SetupEntry] = [], shortcuts: [Shortcut] = [],
    appRules: [AppRule] = [], innerGap: Int = defaultGap, outerGap: Int = defaultGap
  ) {
    self.version = Self.currentVersion
    self.spaces = spaces
    self.setups = setups
    self.shortcuts = shortcuts
    self.appRules = appRules
    self.innerGap = innerGap
    self.outerGap = outerGap
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    // An unversioned legacy file reads as format 1; `decode` reports that none was declared.
    version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
    func entries<T: Decodable>(_ key: CodingKeys, limit: Int) throws -> [T] {
      let array = try c.nestedUnkeyedContainer(forKey: key)
      if let count = array.count, count > limit {
        throw DecodingError.dataCorruptedError(
          forKey: key, in: c, debugDescription: "enter at most \(limit) entries")
      }
      return try c.decode([T].self, forKey: key)
    }
    spaces = try entries(.spaces, limit: Self.maxSpaces)
    setups = c.contains(.setups) ? try c.decode([SetupEntry].self, forKey: .setups) : []
    shortcuts = c.contains(.shortcuts) ? try entries(.shortcuts, limit: Self.maxShortcuts) : []
    shortcuts.removeAll { $0.action == "show-all" }
    appRules = c.contains(.appRules) ? try entries(.appRules, limit: Self.maxAppRules) : []
    nextSpaceID = try c.decodeIfPresent(UInt64.self, forKey: .nextSpaceID)
    innerGap = try c.decodeIfPresent(Int.self, forKey: .innerGap) ?? Self.defaultGap
    outerGap = try c.decodeIfPresent(Int.self, forKey: .outerGap) ?? Self.defaultGap
    borderColor = try c.decodeIfPresent(String.self, forKey: .borderColor)
    borderWidth = try c.decodeIfPresent(Int.self, forKey: .borderWidth) ?? Self.defaultBorderWidth
    windowSnapshots = try c.decodeIfPresent(Bool.self, forKey: .windowSnapshots) ?? false
    barPlacement = try c.decodeIfPresent(BarPlacement.self, forKey: .barPlacement) ?? .centered
    barAutoHide = try c.decodeIfPresent(Bool.self, forKey: .barAutoHide) ?? false
    barTint = try c.decodeIfPresent(Int.self, forKey: .barTint) ?? Self.defaultBarTint
    barTintColor = try c.decodeIfPresent(String.self, forKey: .barTintColor)
    layouts = try c.decodeIfPresent(LayoutPreferences.self, forKey: .layouts) ?? LayoutPreferences()
    cycleLayouts = try c.decodeIfPresent([String].self, forKey: .cycleLayouts)
  }

  /// First-run configuration: four Spaces and the default shortcuts. Setups stay unsaved so
  /// Spaces distribute across displays.
  public static let defaults: Configuration = {
    let spaces = (1...4).map { SpaceEntry(id: UInt64($0), name: "Space \($0)") }
    return Configuration(spaces: spaces, shortcuts: ShortcutAction.defaults(spaces: spaces))
  }()

  public enum BarPlacement: String, Codable, CaseIterable, Sendable { case centered, edges }

  public struct SpaceEntry: Codable, Equatable, Sendable {
    fileprivate static func recognizes(_ name: String) -> Bool {
      CodingKeys(stringValue: name) != nil
    }
    public var id: UInt64
    public var name: String
    public var spaceID: SpaceID { SpaceID(rawValue: id) }
    public init(id: UInt64, name: String) {
      self.id = id
      self.name = name
    }
  }

  /// A saved setup: which display and layout each listed Space gets.
  public struct SetupEntry: Codable, Equatable, Sendable {
    fileprivate static func recognizes(_ name: String) -> Bool {
      CodingKeys(stringValue: name) != nil
    }
    public var builtIn: Bool
    public var externals: Int
    public var spaces: [Placement]
    public init(builtIn: Bool, externals: Int, spaces: [Placement]) {
      self.builtIn = builtIn
      self.externals = externals
      self.spaces = spaces
    }
    public var setup: DisplaySetup { DisplaySetup(hasBuiltIn: builtIn, externalCount: externals) }
  }

  public struct Placement: Codable, Equatable, Sendable {
    fileprivate static func recognizes(_ name: String) -> Bool {
      CodingKeys(stringValue: name) != nil
    }
    public var space: UInt64
    /// `builtin` or `external-N` (1-based, left to right).
    public var display: String
    public var layout: String
    public init(space: UInt64, display: String, layout: String) {
      self.space = space
      self.display = display
      self.layout = layout
    }
  }

  public struct Shortcut: Codable, Equatable, Sendable {
    fileprivate static func recognizes(_ name: String) -> Bool {
      CodingKeys(stringValue: name) != nil
    }
    public var action: String
    public var keys: String
    public init(action: String, keys: String) {
      self.action = action
      self.keys = keys
    }
    /// The Space a Space-targeting action (`<verb>-space-<id>`, e.g. `focus-space-3`) names.
    public var space: UInt64? {
      action.range(of: "-space-", options: .backwards).flatMap { UInt64(action[$0.upperBound...]) }
    }
  }

  public struct AppRule: Codable, Equatable, Sendable, Identifiable {
    fileprivate static func recognizes(_ name: String) -> Bool {
      CodingKeys(stringValue: name) != nil
    }
    /// `immersive` is app-wide: it takes no Space and no match.
    public enum Policy: String, Codable, Sendable { case tile, float, ignore, immersive }

    /// Narrows a rule to windows whose title or AXIdentifier satisfies the comparison.
    public struct Match: Hashable, Codable, Sendable {
      fileprivate static func recognizes(_ name: String) -> Bool {
        CodingKeys(stringValue: name) != nil
      }
      public enum Field: String, Codable, Hashable, Sendable, CaseIterable {
        case title, identifier
      }
      public enum Comparison: String, Codable, Hashable, Sendable, CaseIterable {
        case equals, contains, startsWith, endsWith
      }
      public var field: Field
      public var comparison: Comparison
      public var value: String
      public init(field: Field, comparison: Comparison, value: String) {
        self.field = field
        self.comparison = comparison
        self.value = value
      }

      private static let rootLocale = Locale(identifier: "und")

      fileprivate static func folded(_ text: String) -> String {
        text.folding(options: .caseInsensitive, locale: rootLocale)
      }

      /// Case-insensitive; an empty value or a missing text never matches.
      func matches(title: String?, identifier: String?) -> Bool {
        guard !value.isEmpty, let text = field == .title ? title : identifier else { return false }
        let candidate = Self.folded(text)
        let pattern = Self.folded(value)
        switch comparison {
        case .equals: return candidate == pattern
        case .contains: return candidate.contains(pattern)
        case .startsWith: return candidate.hasPrefix(pattern)
        case .endsWith: return candidate.hasSuffix(pattern)
        }
      }
    }

    /// A rule's identity uses the same case folding as window matching.
    public struct ID: Hashable, Sendable {
      public var bundleID: String
      public var field: Match.Field?
      public var comparison: Match.Comparison?
      public var value: String?
    }

    public var bundleID: String
    public var space: UInt64?
    public var policy: Policy
    public var match: Match?
    public init(
      bundleID: String, space: UInt64? = nil, policy: Policy, match: Match? = nil
    ) {
      self.bundleID = bundleID
      self.space = space
      self.policy = policy
      self.match = match
    }

    public var id: ID { Self.id(bundleID: bundleID, match: match) }

    static func id(bundleID: String, match: Match?) -> ID {
      ID(
        bundleID: bundleID, field: match?.field, comparison: match?.comparison,
        value: match.map { Match.folded($0.value) })
    }
  }

  public var spaceOrder: [SpaceID] { spaces.map(\.spaceID) }

  /// The layouts Cycle Layout visits, in order: `cycleLayouts`, or all when absent.
  public var cycleOrder: [LayoutName] {
    cycleLayouts.map { $0.map(LayoutName.init) } ?? LayoutName.all
  }

  /// The lowest ID never used or retired: `nextSpaceID`, or past every listed ID when that is
  /// higher. `UInt64.max` means no ID is left.
  public var reservedSpaceID: UInt64 {
    max(nextSpaceID ?? 0, Self.reservation(after: spaces.lazy.map(\.id).max()))
  }

  /// A hand edit can drop the highest Space or erase an earlier reservation.
  fileprivate func reservingIDs(from prior: Configuration?) -> Self {
    guard let floor = prior?.reservedSpaceID, floor > reservedSpaceID else { return self }
    var result = self
    result.nextSpaceID = floor
    return result
  }

  /// The reservation that keeps `id` and every ID below it from being handed out again.
  /// Saturates, since `UInt64.max` itself marks exhaustion.
  static func reservation(after id: UInt64?) -> UInt64 {
    let (next, overflow) = (id ?? 0).addingReportingOverflow(1)
    return overflow ? .max : next
  }

  /// The saved mapping for `setup`, or nil when the setup is unsaved.
  public func mapping(for setup: DisplaySetup) -> SetupMapping? {
    guard let entry = setups.first(where: { $0.setup == setup }) else { return nil }
    var assignments: [SpaceID: SpaceAssignment] = [:]
    for p in entry.spaces {
      guard let role = ScreenRole(configName: p.display) else { continue }
      assignments[SpaceID(rawValue: p.space)] = SpaceAssignment(
        role: role, layout: LayoutName(p.layout))
    }
    return SetupMapping(assignments: assignments)
  }

  /// Every saved setup's mapping.
  public var mappings: [DisplaySetup: SetupMapping] {
    Dictionary(setups.map { ($0.setup, mapping(for: $0.setup)!) }) { first, _ in first }
  }

  /// Replaces the saved mapping for `setup` only; every other setup is left as it is.
  public mutating func setMapping(_ mapping: SetupMapping, for setup: DisplaySetup) {
    let placements = spaceOrder.compactMap { id in
      mapping.assignments[id].map {
        Placement(space: id.rawValue, display: $0.role.configName, layout: $0.layout.rawValue)
      }
    }
    let entry = SetupEntry(
      builtIn: setup.hasBuiltIn, externals: setup.externalCount, spaces: placements)
    if let i = setups.firstIndex(where: { $0.setup == setup }) {
      setups[i] = entry
    } else {
      setups.append(entry)
    }
  }

  // MARK: Validation

  /// Every problem in this configuration, each at the field that causes it. Empty when valid.
  /// Settings saves and file reloads both go through this.
  public func validate() -> [ConfigurationIssue] {
    var issues: [ConfigurationIssue] = []
    func issue(_ path: String, _ message: String) {
      issues.append(ConfigurationIssue(path: path, message: message))
    }

    for (field, count, limit) in [
      ("spaces", spaces.count, Self.maxSpaces), ("shortcuts", shortcuts.count, Self.maxShortcuts),
      ("appRules", appRules.count, Self.maxAppRules),
    ] where count > limit {
      issue(field, "enter at most \(limit) entries")
    }
    guard issues.isEmpty else { return issues }
    if version != Self.currentVersion {
      issue("version", "unsupported version \(version); expected \(Self.currentVersion)")
    }
    if spaces.isEmpty { issue("spaces", "at least one Space is required") }
    if let next = nextSpaceID, next < .max, let top = spaces.map(\.id).max(), next <= top {
      issue("nextSpaceID", "must be greater than every Space ID (\(top))")
    }
    for (name, value) in [("innerGap", innerGap), ("outerGap", outerGap)]
    where !Self.gapRange.contains(value) {
      issue(name, "enter a value from \(Self.gapRange.lowerBound) to \(Self.gapRange.upperBound)")
    }
    var spaceIndex: [UInt64: Int] = [:]
    for (i, s) in spaces.enumerated() {
      if let first = spaceIndex[s.id] {
        issue("spaces[\(i)].id", "duplicate Space ID \(s.id); also used by spaces[\(first)]")
      } else {
        spaceIndex[s.id] = i
      }
    }

    var setupIndex: [DisplaySetup: Int] = [:]
    for (i, setup) in setups.enumerated() {
      let path = "setups[\(i)]"
      if setup.externals < 0 || (!setup.builtIn && setup.externals == 0) {
        issue("\(path).externals", "a setup needs at least one display")
        continue
      }
      if setup.externals > DisplaySetup.maxExternals {
        issue("\(path).externals", "enter at most \(DisplaySetup.maxExternals) external displays")
        continue
      }
      if let first = setupIndex[setup.setup] {
        issue(path, "duplicate setup \(setup.setup.key); also defined by setups[\(first)]")
      } else {
        setupIndex[setup.setup] = i
      }
      let roles = setup.setup.roles
      var placed: [UInt64: Int] = [:]
      for (j, p) in setup.spaces.enumerated() {
        let pPath = "\(path).spaces[\(j)]"
        if spaceIndex[p.space] == nil {
          issue("\(pPath).space", "unknown Space ID \(p.space); not listed in spaces")
        }
        if let first = placed[p.space] {
          issue(
            "\(pPath).space",
            "ambiguous: Space \(p.space) is already assigned by \(path).spaces[\(first)]")
        } else {
          placed[p.space] = j
        }
        if ScreenRole(configName: p.display).map({ !roles.contains($0) }) ?? true {
          let names = roles.map(\.configName).joined(separator: ", ")
          issue("\(pPath).display", "unknown display \"\(p.display)\"; this setup has \(names)")
        }
        if !LayoutName.all.contains(LayoutName(p.layout)) {
          let names = LayoutName.all.map(\.rawValue).joined(separator: ", ")
          issue("\(pPath).layout", "unknown layout \"\(p.layout)\"; expected one of \(names)")
        }
      }
    }

    var actions: [String: Int] = [:]
    var combos: [KeyCombo: Int] = [:]
    for (i, s) in shortcuts.enumerated() {
      if let first = actions[s.action] {
        issue(
          "shortcuts[\(i)].action",
          "duplicate action \"\(s.action)\"; also bound by shortcuts[\(first)]")
      } else {
        actions[s.action] = i
      }
      if ShortcutAction.named(s.action) == nil {
        issue("shortcuts[\(i)].action", "unknown action \"\(s.action)\"")
      } else if let space = s.space, spaceIndex[space] == nil {
        issue("shortcuts[\(i)].action", "unknown Space ID \(space); not listed in spaces")
      }
      guard let combo = KeyCombo(s.keys) else {
        issue(
          "shortcuts[\(i)].keys",
          "unreadable keys \"\(s.keys)\"; expected modifiers and a key, e.g. ctrl+opt+g")
        continue
      }
      if !combo.isGlobal {
        issue("shortcuts[\(i)].keys", "\"\(s.keys)\" needs ctrl, opt or cmd")
      } else if let first = combos[combo] {
        issue(
          "shortcuts[\(i)].keys",
          "\(combo) conflicts with shortcuts[\(first)] (\(shortcuts[first].action))")
      } else {
        combos[combo] = i
      }
    }

    var ruleIDs: [AppRule.ID: Int] = [:]
    for (i, r) in appRules.enumerated() {
      if let first = ruleIDs[r.id] {
        issue(
          "appRules[\(i)].bundleID",
          "duplicate rule for \"\(r.bundleID)\"; also defined by appRules[\(first)]")
      } else {
        ruleIDs[r.id] = i
      }
      if let m = r.match, m.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        issue("appRules[\(i)].match.value", "enter a value to match")
      }
      if let space = r.space, spaceIndex[space] == nil {
        issue("appRules[\(i)].space", "unknown Space ID \(space); not listed in spaces")
      }
      if r.policy == .immersive {
        if r.match != nil {
          issue("appRules[\(i)].match", "Immersive applies to the whole app; remove the match")
        }
        if r.space != nil {
          issue("appRules[\(i)].space", "Immersive takes no Space; remove it")
        }
      }
    }
    if let color = borderColor, !Self.isHexColor(color) {
      issue("borderColor", "enter a color as #RRGGBB, e.g. #3478F6")
    }
    if !Self.borderWidthRange.contains(borderWidth) {
      let r = Self.borderWidthRange
      issue("borderWidth", "enter a value from \(r.lowerBound) to \(r.upperBound)")
    }
    if !Self.barTintRange.contains(barTint) {
      let r = Self.barTintRange
      issue("barTint", "enter a value from \(r.lowerBound) to \(r.upperBound)")
    }
    if let color = barTintColor, color != Self.accentTint, !Self.isHexColor(color) {
      issue("barTintColor", "enter accent or a color as #RRGGBB, e.g. #3478F6")
    }
    for (name, value, range) in [
      ("stackWidth", layouts.stackWidth, LayoutPreferences.stackWidthRange),
      ("monocleWidth", layouts.monocleWidth, LayoutPreferences.monocleSizeRange),
      ("monocleHeight", layouts.monocleHeight, LayoutPreferences.monocleSizeRange),
      ("bspRatio", layouts.bspRatio, LayoutPreferences.bspRatioRange),
      ("gridColumns", layouts.gridColumns, LayoutPreferences.gridColumnsRange),
      ("trackGroupSize", layouts.trackGroupSize, LayoutPreferences.trackGroupSizeRange),
      ("scrollingWidth", layouts.scrollingWidth, LayoutPreferences.scrollingWidthRange),
    ] where !range.contains(value) {
      issue("layouts.\(name)", "enter a value from \(range.lowerBound) to \(range.upperBound)")
    }
    if let favorites = cycleLayouts {
      if favorites.isEmpty { issue("cycleLayouts", "keep at least one layout") }
      var seen: [String: Int] = [:]
      for (i, name) in favorites.enumerated() {
        if !LayoutName.all.contains(LayoutName(name)) {
          let names = LayoutName.all.map(\.rawValue).joined(separator: ", ")
          issue("cycleLayouts[\(i)]", "unknown layout \"\(name)\"; expected one of \(names)")
        } else if let first = seen[name] {
          issue("cycleLayouts[\(i)]", "duplicate layout \"\(name)\"; also listed at [\(first)]")
        } else {
          seen[name] = i
        }
      }
    }
    return issues
  }

  private static func isHexColor(_ s: String) -> Bool {
    s.utf8.count == 7 && s.utf8.first == UInt8(ascii: "#")
      && s.utf8.dropFirst().allSatisfy {
        ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102)
      }
  }

  // MARK: JSON

  /// Decodes and validates a configuration file.
  public static func parse(_ data: Data) throws(ConfigurationError) -> Configuration {
    try decode(data).configuration
  }

  /// Inspect names, not values: a newer Ballast can write JSON we cannot round-trip.
  private struct Body: Decodable {
    private struct Key: CodingKey {
      let stringValue: String
      var intValue: Int? { nil }
      init(stringValue: String) { self.stringValue = stringValue }
      init?(intValue: Int) { nil }
    }

    let configuration: Configuration
    let unknownKeys: [String]

    init(from decoder: Decoder) throws {
      configuration = try Configuration(from: decoder)
      let root = try decoder.container(keyedBy: Key.self)
      var unknown = root.allKeys.compactMap { key in
        Configuration.CodingKeys(stringValue: key.stringValue) == nil ? key.stringValue : nil
      }
      typealias Fields = KeyedDecodingContainer<Key>
      func inspect(_ fields: Fields, _ recognizes: (String) -> Bool) {
        for key in fields.allKeys where !recognizes(key.stringValue) {
          unknown.append(Configuration.path(fields.codingPath + [key]))
        }
      }
      func entries(
        _ parent: Fields, _ name: String, _ recognizes: (String) -> Bool,
        nested: (Fields) throws -> Void = { _ in }
      ) throws {
        let key = Key(stringValue: name)
        guard parent.contains(key) else { return }
        var array = try parent.nestedUnkeyedContainer(forKey: key)
        while !array.isAtEnd {
          let entry = try array.nestedContainer(keyedBy: Key.self)
          inspect(entry, recognizes)
          try nested(entry)
        }
      }
      func object(_ parent: Fields, _ name: String, _ recognizes: (String) -> Bool) throws {
        let key = Key(stringValue: name)
        if parent.contains(key), try !parent.decodeNil(forKey: key) {
          inspect(try parent.nestedContainer(keyedBy: Key.self, forKey: key), recognizes)
        }
      }
      try object(root, "layouts", LayoutPreferences.recognizes)
      try entries(root, "spaces", SpaceEntry.recognizes)
      try entries(root, "setups", SetupEntry.recognizes) {
        try entries($0, "spaces", Placement.recognizes)
      }
      try entries(root, "shortcuts", Shortcut.recognizes)
      try entries(root, "appRules", AppRule.recognizes) {
        try object($0, "match", AppRule.Match.recognizes)
      }
      unknownKeys = unknown.sorted()
    }
  }

  /// Decodes and validates a configuration file without writing anything. `declaredVersion` is
  /// the format the file names, nil for an unversioned legacy file, so a caller can tell a
  /// file that needs rewriting in the current format from one that is already current.
  public static func decode(
    _ data: Data
  ) throws(ConfigurationError) -> ConfigurationStore.File {
    struct Header: Decodable { var version: Int? }
    let header: Header
    do {
      header = try JSONDecoder().decode(Header.self, from: data)
    } catch {
      throw ConfigurationError(issues: [issue(for: error)])
    }
    if let version = header.version, version != currentVersion {
      let message =
        version > currentVersion
        ? "format \(version) is from a newer Ballast; this Ballast reads format \(currentVersion) "
          + "and unversioned files. Update Ballast to use this file; it was left unchanged"
        : "format \(version) does not exist; set version to \(currentVersion)"
      throw ConfigurationError(issues: [ConfigurationIssue(path: "version", message: message)])
    }
    let body: Body
    do {
      body = try JSONDecoder().decode(Body.self, from: data)
    } catch {
      throw ConfigurationError(issues: [issue(for: error)])
    }
    let issues = body.configuration.validate()
    guard issues.isEmpty else { throw ConfigurationError(issues: issues) }
    return ConfigurationStore.File(
      configuration: body.configuration, declaredVersion: header.version, data: data,
      unknownKeys: body.unknownKeys)
  }

  /// One step per older format, in order: `migrations[n]` turns a format `n` file (0 is
  /// unversioned) into format `n + 1`. Steps are pure, so a file always migrates the same way.
  static let migrations: [@Sendable (inout [String: Any]) -> Void] = [
    { $0["version"] = 1 }  // Unversioned files already have format 1's shape.
  ]

  /// Runs every step from `version` (nil: unversioned) on, then decodes and validates the
  /// result, which must be the current format. Writes nothing.
  static func migrate(
    _ data: Data, from version: Int?,
    steps: [@Sendable (inout [String: Any]) -> Void] = migrations
  ) throws(ConfigurationError) -> Configuration {
    let start = version ?? 0
    guard start < steps.count,
      var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else {
      throw ConfigurationError(issues: [
        ConfigurationIssue(path: "version", message: "no upgrade from format \(start)")
      ])
    }
    for step in steps[start...] { step(&json) }
    guard let migrated = try? JSONSerialization.data(withJSONObject: json) else {
      throw ConfigurationError(issues: [
        ConfigurationIssue(path: "", message: "the upgraded file is not valid JSON")
      ])
    }
    let file = try decode(migrated)
    guard file.declaredVersion == currentVersion else {
      let declared = file.declaredVersion.map(String.init) ?? "none"
      throw ConfigurationError(issues: [
        ConfigurationIssue(
          path: "version",
          message: "the upgrade ended at format \(declared), not \(currentVersion)")
      ])
    }
    return file.configuration
  }

  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }

  private static func issue(for error: Error) -> ConfigurationIssue {
    guard let error = error as? DecodingError else {
      return ConfigurationIssue(path: "", message: "\(error)")
    }
    switch error {
    case .keyNotFound(let key, let ctx):
      return ConfigurationIssue(path: path(ctx.codingPath + [key]), message: "missing")
    case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx), .dataCorrupted(let ctx):
      let underlying = (ctx.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey]
      return ConfigurationIssue(
        path: path(ctx.codingPath),
        message: (underlying as? String).map { "\(ctx.debugDescription) \($0)" }
          ?? ctx.debugDescription)
    @unknown default:
      return ConfigurationIssue(path: "", message: "\(error)")
    }
  }

  private static func path(_ keys: [CodingKey]) -> String {
    keys.reduce(into: "") { out, key in
      if let i = key.intValue {
        out += "[\(i)]"
      } else {
        out += out.isEmpty ? key.stringValue : ".\(key.stringValue)"
      }
    }
  }
}

/// One problem, located by its field path (`setups[1].spaces[0].layout`).
public struct ConfigurationIssue: Equatable, Sendable, CustomStringConvertible {
  public let path: String
  public let message: String
  public var description: String { path.isEmpty ? message : "\(path): \(message)" }
}

public struct ConfigurationError: Error, Equatable, CustomStringConvertible {
  public let issues: [ConfigurationIssue]
  public var description: String { issues.map(\.description).joined(separator: "\n") }
}

/// Every Space ID has been handed out or retired; nothing was added.
public struct SpaceIDsExhausted: Error, Equatable, CustomStringConvertible {
  public init() {}
  public var description: String { "Not added: every Space ID has already been used" }
}

/// Reads and writes the configuration file. `active` is always the last valid configuration.
public struct ConfigurationStore {
  private static let maxBytes = 1024 * 1024

  public static var defaultURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appending(path: ".config/ballast/config.json")
  }

  /// The file as read: its configuration, the format it declared (nil for an unversioned legacy
  /// file) and the exact bytes it came from.
  public struct File: Equatable, Sendable {
    public let configuration: Configuration
    public let declaredVersion: Int?
    let data: Data
    let unknownKeys: [String]

    var warning: String? {
      guard !unknownKeys.isEmpty else { return nil }
      return "Unknown keys in config.json: \(unknownKeys.joined(separator: ", ")). "
        + "Ballast ignores them and won’t save over them. Check the names or update Ballast."
    }
  }

  /// An older file Ballast rewrote in the current format, and where its original bytes are.
  public struct Migration: Equatable, Sendable, CustomStringConvertible {
    /// The format it was in; nil for an unversioned file.
    public let from: Int?
    public let backup: URL
    public let file: URL
    public var description: String {
      "Upgraded \(file.lastPathComponent) from "
        + (from.map { "format \($0)" } ?? "an unversioned file")
        + " to format \(Configuration.currentVersion). The original is saved at \(backup.path). "
        + "To restore it, quit Ballast and copy that file over \(file.path)."
    }
  }

  /// The file changed outside Ballast since it was last read or written; nothing was written.
  public struct StaleFile: Error, CustomStringConvertible {
    /// The file as found on disk.
    public let found: Data
    public var description: String { "the configuration file changed since Ballast read it" }
  }

  /// A Settings edit held back because the file changed since Ballast read it.
  public struct HeldEdit {
    public let change: (inout Configuration) throws -> Void
    /// The Spaces the edit removes, and where their windows go.
    public let destinations: [SpaceID: SpaceID]
    /// The file the edit was held against; keeping it over any other version stops.
    public let file: Data

    public init(
      change: @escaping (inout Configuration) throws -> Void,
      destinations: [SpaceID: SpaceID], file: Data
    ) {
      self.change = change
      self.destinations = destinations
      self.file = file
    }
  }

  public let url: URL
  package private(set) var lastValid: Configuration?
  public var active: Configuration { lastValid ?? .defaults }
  public private(set) var warning: String?
  /// Only an absent directory entry is a first run. A broken link must go through `read`.
  public var hasFile: Bool {
    var info = stat()
    return lstat(url.path, &info) == 0 || errno != ENOENT
  }
  /// Settings must still find the original on disk when retrying a deferred upgrade.
  private var known: (data: Data, upgradePending: Bool)?
  /// The last older file Ballast upgraded, if any.
  public private(set) var migration: Migration?
  /// Where originals of upgraded files are kept: private to the user, never overwritten.
  public var backupDirectory: URL { url.deletingLastPathComponent().appending(path: "backups") }
  var steps = Configuration.migrations
  /// Runs once the replacement is staged, before the original and its backup are rechecked.
  var afterStaging: () -> Void = {}
  var exchange: (URL, URL) throws -> Void = { staged, target in
    // Parent paths can include system symlinks such as /var. Protect the two entries.
    let dir = open(target.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard dir >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(dir) }
    let flags = UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)
    guard renameatx_np(dir, staged.lastPathComponent, dir, target.lastPathComponent, flags) == 0
    else {
      if errno == ENOENT { throw StaleFile(found: Data()) }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  public init(url: URL = defaultURL) { self.url = url }

  /// Loads the file, writing defaults on first run. On any error `active` is unchanged.
  public mutating func load() throws {
    guard hasFile else {
      let config = Configuration.defaults.reservingIDs(from: lastValid)
      try write(config, to: url)
      lastValid = config
      return
    }
    try accept(try read())
  }

  /// Reads and validates the file as it is now, by path, so an editor that replaces the file
  /// is read like one that writes in place. Changes nothing until `accept`.
  public func read() throws -> File {
    try read(at: url)
  }

  private func read(at target: URL) throws -> File {
    try Configuration.decode(bytes(at: target))
  }

  /// Follow symlinks, but check and read the same descriptor, even during upgrade rechecks.
  private func bytes(at target: URL) throws -> Data {
    func unreadable(_ reason: String) -> ConfigurationError {
      ConfigurationError(issues: [
        ConfigurationIssue(path: "", message: "cannot read \(url.path): \(reason)")
      ])
    }
    let fd = open(target.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw unreadable(String(cString: strerror(errno))) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw unreadable(String(cString: strerror(errno))) }
    guard info.st_mode & S_IFMT == S_IFREG else { throw unreadable("not a regular file") }
    guard info.st_size >= 0, info.st_size <= Self.maxBytes else {
      throw unreadable("file exceeds 1 MiB")
    }
    let data: Data
    do {
      // Probe one byte beyond the inspected size rather than accepting a growing file's prefix.
      data = try handle.read(upToCount: Int(info.st_size) + 1) ?? Data()
    } catch {
      throw unreadable(error.localizedDescription)
    }
    guard data.count == info.st_size else { throw unreadable("file changed while reading") }
    return data
  }

  /// Show a valid file during a recovery hold without upgrading it or authorizing a save.
  mutating func preview(_ file: File) {
    lastValid = file.configuration.reservingIDs(from: lastValid)
    warning = file.warning
    known = nil
  }

  /// Accepts a valid file. Defer even an automatic upgrade if rewriting would lose unknown
  /// fields. Otherwise back up the exact bytes before upgrading an older format.
  public mutating func accept(_ file: File) throws {
    guard file.declaredVersion != Configuration.currentVersion, file.unknownKeys.isEmpty else {
      warning = file.warning
      lastValid = file.configuration.reservingIDs(from: lastValid)
      known = (file.data, false)
      return
    }
    let config = try Configuration.migrate(file.data, from: file.declaredVersion, steps: steps)
      .reservingIDs(from: lastValid)
    do {
      try save(config, moving: [:], in: nil, over: file.data, requireFile: true)
    } catch {
      // Only defer persistence of the same, successfully migrated file.
      guard (try? bytes(at: url)) == file.data else { throw error }
      lastValid = config
      known = (file.data, true)
      migration = nil
      warning =
        (error as? ConfigurationError)?.description
        ?? "\(url.lastPathComponent) was not upgraded: \(error.localizedDescription)"
    }
  }

  /// Validates and atomically writes `config`. Refuses to replace a file that is malformed,
  /// invalid or from a newer Ballast, so a hand edit is never lost, and throws `StaleFile`
  /// for a valid file that changed since it was last read or written. With a `recovery`
  /// store (no session tracks windows live), each Space `destinations` removes first hands
  /// its saved windows over there; a failed write puts the recovery state back, so neither
  /// file changes alone and no requested move is dropped silently.
  public mutating func save(
    _ config: Configuration, moving destinations: [SpaceID: SpaceID] = [:],
    in recovery: RecoveryStore? = nil
  ) throws {
    try save(
      config, moving: destinations, in: recovery, over: known?.data,
      requireFile: known?.upgradePending == true)
  }

  /// Keep My Change: applies `edit` on top of the file it was held against, as one save. The
  /// result must give every Space it drops that still holds windows in `recovery` (one
  /// `running` lists) a destination it keeps, or nothing is written and `StrandedSpaces`
  /// names them; a file that changed again throws `StaleFile`. `moveSaved` hands removed
  /// Spaces' saved windows over in `recovery` too, for when no session tracks them live.
  public mutating func keep(
    _ edit: HeldEdit, over running: Configuration, recovery: RecoveryStore, moveSaved: Bool,
    live: Set<SpaceID> = []
  ) throws -> Configuration {
    let file = try read()
    guard file.data == edit.file else { throw StaleFile(found: file.data) }
    var next = file.configuration.reservingIDs(from: running)
    try edit.change(&next)
    if let stranded = try recovery.load().stranded(
      by: file, running: running, after: next, resolved: edit.destinations, live: live)
    {
      throw stranded
    }
    try save(
      next, moving: edit.destinations, in: moveSaved ? recovery : nil, over: file.data,
      requireFile: true)
    return next
  }

  private mutating func save(
    _ config: Configuration, moving destinations: [SpaceID: SpaceID], in recovery: RecoveryStore?,
    over expected: Data?, requireFile: Bool
  ) throws {
    let issues = config.validate()
    guard issues.isEmpty else { throw ConfigurationError(issues: issues) }
    var upgrade: (notice: Migration, original: Data)?
    // Use the same destination for the stale check, backup and atomic replacement.
    let target = url.resolvingSymlinksInPath()
    if hasFile {
      let file = try read(at: target)
      guard file.data == expected else { throw StaleFile(found: file.data) }
      if let warning = file.warning {
        throw ConfigurationError(issues: [ConfigurationIssue(path: "", message: warning)])
      }
      if file.declaredVersion != Configuration.currentVersion {
        let backup = try backUp(file.data, from: file.declaredVersion, replacing: target)
        upgrade = (Migration(from: file.declaredVersion, backup: backup, file: url), file.data)
      }
    } else if requireFile {
      throw StaleFile(found: Data())
    }
    var before: RecoveryState?
    if let recovery, !destinations.isEmpty {
      let state = try recovery.load()
      var moved = state
      moved.moveSpaces(destinations)
      if moved != state {
        try recovery.save(moved)
        before = state
      }
    }
    do {
      try write(config, to: target, upgrading: upgrade.map { ($0.original, $0.notice.backup) })
    } catch {
      if let before { try? recovery?.save(before) }
      throw error
    }
    lastValid = config
    if let upgrade { migration = upgrade.notice }
  }

  /// Copies `data` to a private file named for its format and content, durably, before the
  /// original is replaced. A backup already holding these bytes is reused; one holding other
  /// bytes is never overwritten.
  private func backUp(_ data: Data, from version: Int?, replacing original: URL) throws -> URL {
    let hash = SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
    let name =
      "\(url.deletingPathExtension().lastPathComponent)."
      + "\(version.map { "format-\($0)" } ?? "unversioned").\(hash).json"
    let target = backupDirectory.appending(path: name)
    let files = FileManager.default
    do {
      try files.createDirectory(
        at: backupDirectory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      if files.fileExists(atPath: target.path) {
        guard backupHolds(data, at: target, apartFrom: original) else {
          throw CocoaError(.fileWriteFileExists)
        }
        return target
      }
      let temp = backupDirectory.appending(path: ".\(name).\(UUID().uuidString)")
      guard
        files.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600])
      else { throw CocoaError(.fileWriteNoPermission) }
      defer { try? files.removeItem(at: temp) }
      let handle = try FileHandle(forWritingTo: temp)
      defer { try? handle.close() }
      try handle.write(contentsOf: data)
      try handle.synchronize()
      try files.linkItem(at: temp, to: target)  // Fails rather than replace an existing file.
    } catch {
      throw ConfigurationError(issues: [
        ConfigurationIssue(
          path: "",
          message: "not upgraded: cannot back up the original to \(target.path) "
            + "(\(error.localizedDescription)); \(url.lastPathComponent) was left unchanged")
      ])
    }
    return target
  }

  /// Only a regular file that holds `data` and is not `original` itself can restore it. A
  /// link can make the upgrade overwrite its own backup.
  private func backupHolds(_ data: Data, at backup: URL, apartFrom original: URL) -> Bool {
    var source = stat()
    var copy = stat()
    return stat(original.path, &source) == 0 && lstat(backup.path, &copy) == 0
      && copy.st_mode & S_IFMT == S_IFREG
      && (source.st_dev != copy.st_dev || source.st_ino != copy.st_ino)
      && (try? bytes(at: backup)) == data
  }

  private mutating func write(
    _ config: Configuration, to target: URL, upgrading upgrade: (original: Data, backup: URL)? = nil
  ) throws {
    let data = try config.encoded()
    guard data.count <= Self.maxBytes else {
      throw ConfigurationError(issues: [
        ConfigurationIssue(path: "", message: "cannot save \(url.path): file exceeds 1 MiB")
      ])
    }
    if let upgrade {
      try writeUpgrade(data, to: target, replacing: upgrade.original, backedUpAt: upgrade.backup)
    } else {
      try FileManager.default.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: target, options: .atomic)
    }
    warning = nil
    known = (data, false)
  }

  private func writeUpgrade(
    _ data: Data, to target: URL, replacing original: Data, backedUpAt backup: URL
  ) throws {
    let lostBackup = ConfigurationError(issues: [
      ConfigurationIssue(
        path: "",
        message: "not upgraded: the backup of the original at \(backup.path) is missing or "
          + "changed; \(url.lastPathComponent) was left unchanged")
    ])
    let staged = target.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
    let fd = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var discard = true
    defer { if discard { unlink(staged.path) } }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.synchronize()
    try handle.close()
    afterStaging()

    let latest = try bytes(at: target)
    guard latest == original, url.resolvingSymlinksInPath() == target else {
      throw StaleFile(found: latest)
    }
    guard backupHolds(original, at: backup, apartFrom: target) else { throw lostBackup }
    // Swap requires an existing destination and retains the exact file that won the race.
    try exchange(staged, target)
    let displaced = try? bytes(at: staged)
    let unedited = displaced == original && url.resolvingSymlinksInPath() == target
    // The displaced original is discarded only once the reported backup is still exact.
    if unedited, backupHolds(original, at: backup, apartFrom: staged) { return }

    // Never discard a competing edit, even if another writer prevents rollback.
    discard = false
    guard (try? bytes(at: target)) == data,
      (try? exchange(staged, target)) != nil,
      (try? bytes(at: staged)) == data
    else {
      throw ConfigurationError(issues: [
        ConfigurationIssue(
          path: "",
          message: "\(url.path) changed during upgrade. Check both it and \(staged.path).")
      ])
    }
    discard = true
    if unedited { throw lostBackup }
    throw StaleFile(found: displaced ?? Data())
  }
}

extension ScreenRole {
  /// The name used in the configuration file: `builtin` or `external-N`.
  public var configName: String {
    switch self {
    case .builtIn: "builtin"
    case .external(let n): "external-\(n)"
    }
  }

  public init?(configName: String) {
    if configName == "builtin" {
      self = .builtIn
    } else if configName.hasPrefix("external-"), let n = Int(configName.dropFirst(9)), n > 0 {
      self = .external(n)
    } else {
      return nil
    }
  }
}
