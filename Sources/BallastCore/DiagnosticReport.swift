import Foundation

/// A problem the report may name. A closed set: free-text errors can quote paths, titles and
/// other private values, so the report states only which kind of problem exists.
public enum DiagnosticIssue: String, CaseIterable, Sendable {
  case accessibilityOff = "Ballast is not managing windows: Accessibility access is off"
  case managementHeld = "Ballast is not managing windows until Reload Config succeeds"
  case configurationRejected = "The last reload or Settings save was refused"
  case editHeld = "A Settings change is waiting on a changed config.json"
  case spacesStranded = "The file on disk drops Spaces that still hold windows"
  case shortcutConflicts = "Some shortcuts are held by macOS or another app"
}

/// Everything the report may read. Each field is a number, a flag or a value from a closed set;
/// the version strings are printed only when they are plain version numbers.
/// Window titles, app names, Space names, paths, app rules and raw configuration never reach it
/// as text: they are only counted. App trouble is counted by owner and window identity.
public struct DiagnosticSnapshot: Sendable {
  /// The observer stops publishing during a manual pause, even with Accessibility granted.
  public enum Session: Sendable {
    case active(spaces: [SpaceSummary], windows: [WindowSummary], trouble: TroubleState)
    case restoring
    case paused(notRestored: Int)
  }

  public var appVersion: String
  public var systemVersion: String
  public var architecture: String
  public var accessibility: ManagerState
  public var displays: [DisplayDescriptor]
  public var configuration: Configuration
  public var session: Session
  public var issues: [DiagnosticIssue]

  public init(
    appVersion: String, systemVersion: String, architecture: String, accessibility: ManagerState,
    displays: [DisplayDescriptor], configuration: Configuration, session: Session,
    issues: [DiagnosticIssue]
  ) {
    self.appVersion = appVersion
    self.systemVersion = systemVersion
    self.architecture = architecture
    self.accessibility = accessibility
    self.displays = displays
    self.configuration = configuration
    self.session = session
    self.issues = issues
  }
}

/// The local diagnostic report: built only from a `DiagnosticSnapshot`, shown to the user
/// first, and written to disk only to the place they pick. Nothing here touches the network.
public enum DiagnosticReport {
  public enum SaveOutcome: Equatable, Sendable {
    case saved
    /// No destination was chosen: nothing was written.
    case cancelled
    /// The write failed; nothing is left at the destination. The text never names the path.
    case failed(String)
  }

  /// The most Space lines printed; the rest are counted.
  static let maxSpaceLines = 32
  /// Trouble counts above this print as `more than` it.
  static let maxCount = 99

  public static func text(for snapshot: DiagnosticSnapshot) -> String {
    var out = [
      "Ballast diagnostic report",
      "Counts and settings only: no window titles, app names, Space names, paths, user names "
        + "or file contents.",
      "",
      "App: Ballast \(appVersion(snapshot.appVersion))",
      "macOS: \(systemVersion(snapshot.systemVersion))",
      "Architecture: \(architecture(snapshot.architecture))",
      "Accessibility: \(access(snapshot.accessibility))",
      "",
    ]
    out += displayLines(snapshot.displays)
    out += [""]
    out += configurationLines(snapshot.configuration)
    out += [""]
    let running = snapshot.accessibility == .running
    let issues = DiagnosticIssue.allCases.filter {
      $0 == .accessibilityOff ? !running : snapshot.issues.contains($0)
    }
    var problems = issues.map { "  \($0.rawValue)" }
    switch snapshot.session {
    case .restoring:
      out.append("Live state: not available (pausing tiling)")
      problems.append("  Window restoration in progress")
    case .paused(let notRestored):
      out.append("Live state: not available (tiling paused)")
      if notRestored > 0 {
        problems.append("  Windows not restored: \(count(notRestored))")
      }
    case .active(let spaces, let windows, let trouble):
      out += liveLines(spaces: running ? spaces : [], windows: windows)
      if running, trouble.restoresToCheck > 0 {
        problems.append("  Windows awaiting a restore check: \(count(trouble.restoresToCheck))")
      }
      if running, !trouble.unresponsive.isEmpty {
        problems.append("  Apps not responding: \(count(trouble.unresponsive.count))")
      }
      if running, !trouble.unresolved.isEmpty {
        problems.append("  Windows that may still be hidden: \(count(trouble.unresolved.count))")
      }
    }
    out += ["", "Problems:"]
    out += problems.isEmpty ? ["  none"] : problems
    return out.joined(separator: "\n") + "\n"
  }

  /// Writes `text` (the exact text the user previewed) to `url`. A nil `url` is the user
  /// cancelling the save panel: nothing is written.
  public static func save(_ text: String, to url: URL?) -> SaveOutcome {
    guard let url else { return .cancelled }
    do {
      try Data(text.utf8).write(to: url, options: .atomic)
      return .saved
    } catch {
      return .failed("The report could not be saved there. Choose another location.")
    }
  }

  /// A Ballast version such as `0.3.0 (7)` or the candidate `1.0.0-rc.2 (44)`, and nothing
  /// else; any other text becomes `unknown`.
  static func appVersion(_ value: String) -> String {
    value.wholeMatch(of: /[0-9]+(\.[0-9]+){0,3}(-rc\.[0-9]+)?( \([0-9]+\))?/) == nil
      ? "unknown" : value
  }

  /// A macOS version such as `15.2.0` and nothing else.
  static func systemVersion(_ value: String) -> String {
    value.wholeMatch(of: /[0-9]+(\.[0-9]+){0,2}/) == nil ? "unknown" : value
  }

  private static func count(_ n: Int) -> String {
    n > maxCount ? "more than \(maxCount)" : "\(n)"
  }

  private static func architecture(_ value: String) -> String {
    ["arm64", "x86_64"].contains(value) ? value : "other"
  }

  private static func access(_ state: ManagerState) -> String {
    switch state {
    case .running: "granted"
    case .needsPermission: "not granted"
    case .suspended: "turned off while running"
    }
  }

  private static func size(_ frame: DisplayFrame) -> String {
    "\(Int(frame.width.rounded()))×\(Int(frame.height.rounded())) at "
      + "\(Int(frame.x.rounded())),\(Int(frame.y.rounded()))"
  }

  private static func displayLines(_ displays: [DisplayDescriptor]) -> [String] {
    guard case .recognized(let placement) = SetupRecognizer.recognize(displays) else {
      return ["Displays: not available"]
    }
    let setup = placement.setup
    var lines = [
      "Displays: \(setup.roles.count) (\(setup.hasBuiltIn ? "built-in" : "no built-in"), "
        + "\(setup.externalCount) external)"
    ]
    for role in setup.roles {
      guard let id = placement.displays[role], let display = displays.first(where: { $0.id == id })
      else { continue }
      let name: String
      switch role {
      case .builtIn: name = "built-in"
      case .external(let n): name = "external-\(n)"
      }
      lines.append("  \(name): \(size(display.frame))")
    }
    let mirrors = displays.filter { $0.mirrorOf != nil }.count
    if mirrors > 0 { lines.append("  mirrored displays: \(mirrors)") }
    return lines
  }

  /// A layout name only when it is one Ballast defines; anything else is just "other".
  private static func layout(_ name: String) -> String {
    LayoutName.all.contains(LayoutName(name)) ? name : "other"
  }

  private static func configurationLines(_ config: Configuration) -> [String] {
    var counts: [String: Int] = [:]
    for placement in config.setups.flatMap(\.spaces) {
      counts[layout(placement.layout), default: 0] += 1
    }
    let layouts = counts.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }
    return [
      "Configuration:",
      "  Spaces: \(config.spaces.count)",
      "  Saved display setups: \(config.setups.count)",
      "  App rules: \(config.appRules.count)",
      "  Shortcuts: \(config.shortcuts.count)",
      "  Layouts in saved setups: \(layouts.isEmpty ? "none" : layouts.joined(separator: ", "))",
    ]
  }

  private static func liveLines(spaces: [SpaceSummary], windows: [WindowSummary]) -> [String] {
    guard !spaces.isEmpty else {
      return ["Live state: not available (Ballast is not tracking windows)"]
    }
    var lines = [
      "Live state:",
      "  Windows: \(windows.count) (floating \(windows.filter(\.floating).count), "
        + "hidden \(windows.filter(\.concealed).count))",
    ]
    for (i, space) in spaces.prefix(maxSpaceLines).enumerated() {
      let count = windows.filter { $0.space == space.id }.count
      lines.append(
        "  Space \(i + 1): \(layout(space.layout.rawValue)), \(count) "
          + "\(count == 1 ? "window" : "windows")\(space.shown ? ", shown" : "")")
    }
    let more = spaces.count - maxSpaceLines
    if more > 0 { lines.append("  … \(more) more Spaces") }
    return lines
  }
}
