import BallastCore
import Foundation
import Testing

/// Values that must never appear in a report, seeded into every field that could leak them.
private let secrets = [
  "Quarterly Taxes.xlsx", "SecretApp", "com.secret.bundle", "/Users/jdoe/Private",
  "jdoe", "Jane's Space", "hunter2", "ssh-key-title", "custom-layout-name",
]

private let ids = SpaceModel(names: ["One", "Two"]).spaceOrder

private func snapshot(
  spaces: Bool = true, displays: [DisplayDescriptor]? = nil, issues: [DiagnosticIssue] = [],
  version: String = "0.3.0 (7)", system: String = "15.2.0", access: ManagerState = .running,
  trouble: TroubleState = TroubleState(), name: WindowName? = nil
) -> DiagnosticSnapshot {
  var config = Configuration(
    spaces: [
      .init(id: 1, name: "Jane's Space"), .init(id: 2, name: "jdoe"),
    ],
    setups: [
      .init(
        builtIn: true, externals: 1,
        spaces: [
          .init(space: 1, display: "builtin", layout: "stack"),
          .init(space: 2, display: "external-1", layout: "custom-layout-name"),
        ])
    ],
    shortcuts: [.init(action: "focus-space-1", keys: "hunter2")],
    appRules: [
      .init(
        bundleID: "com.secret.bundle", policy: .float,
        match: .init(field: .title, comparison: .contains, value: "Quarterly Taxes.xlsx"))
    ])
  config.borderColor = "#123456"
  let live =
    spaces
    ? [
      SpaceSummary(
        id: ids[0], name: "Jane's Space", screen: 1, shown: true, focused: true, layout: .grid),
      SpaceSummary(
        id: ids[1], name: "jdoe", screen: 1, shown: false, focused: false,
        layout: LayoutName("custom-layout-name")),
    ] : []
  let windows =
    spaces
    ? [
      WindowSummary(
        id: WindowID(pid: 42, number: 1), app: "SecretApp", title: "Quarterly Taxes.xlsx",
        name: name, space: ids[0], floating: true),
      WindowSummary(
        id: WindowID(pid: 43, number: 2), app: "SecretApp", title: "/Users/jdoe/Private",
        space: ids[1], concealed: true),
    ] : []
  return DiagnosticSnapshot(
    appVersion: version, systemVersion: system, architecture: "arm64", accessibility: access,
    displays: displays ?? [
      DisplayDescriptor(
        id: 11, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1512, height: 982)),
      DisplayDescriptor(
        id: 12, isBuiltIn: false, frame: DisplayFrame(x: 1512, y: 0, width: 2560, height: 1440)),
    ], configuration: config, session: .active(spaces: live, windows: windows, trouble: trouble),
    issues: issues)
}

@Suite struct DiagnosticReportTests {
  @Test func containsNoSeededSensitiveValue() throws {
    let trouble = TroubleState(
      unresponsive: [42: "SecretApp", 99: "jdoe"],
      unresolved: [WindowID(pid: 42, number: 1): "SecretApp", WindowID(pid: 99, number: 7): "jdoe"])
    let data = snapshot(issues: DiagnosticIssue.allCases, trouble: trouble)
    var tracker = WindowTracker()
    let id = WindowID(pid: 42, number: 1)
    tracker.reconcile(pid: id.pid, listed: [id], alive: nil)
    let name = try #require(tracker.name(of: id))
    tracker.rename(name, to: "Private nickname")
    let before = DiagnosticReport.text(for: data)
    let text = DiagnosticReport.text(
      for: snapshot(issues: DiagnosticIssue.allCases, trouble: trouble, name: tracker.name(of: id)))
    #expect(text == before)
    for secret in secrets { #expect(!text.contains(secret), "leaked \(secret)") }
    #expect(!text.contains("#123456"))
    #expect(!text.contains("pid") && !text.contains("42") && !text.contains("99"))
    #expect(text.contains("Apps not responding: 2"))
    #expect(text.contains("Windows that may still be hidden: 2"))
  }

  @Test func versionStringsCannotCarryPathsOrNames() {
    let text = DiagnosticReport.text(for: snapshot(version: "/Users/jdoe/Private\nhunter2"))
    #expect(!text.contains("/Users"))
    #expect(!text.contains("hunter2"))
    #expect(!text.contains("jdoe"))
    #expect(text.contains("App: Ballast unknown"))
  }

  @Test func releaseCandidatesKeepTheirSuffixAndBuild() {
    for accepted in ["1.0.0-rc.2 (44)", "1.0.0-rc.2", "0.3.0 (7)", "0.3.0", "1.0.0-rc.12 (130)"] {
      #expect(
        DiagnosticReport.text(for: snapshot(version: accepted)).contains(
          "App: Ballast \(accepted)\n"))
    }
    for rejected in [
      "1.0.0-beta.1 (44)", "1.0.0-rc (44)", "1.0.0-rc.x", "1.0.0-rc.2-rc.3", "1.0.0-rc.2 (44",
      "1.0.0-rc.2 (/Users/jdoe)", "1.0.0-rc.2\n(44)", "1.0.0-rc.2 (44)\nhunter2", "-rc.2",
      "1..0", "1.0.0 (44) (45)", "", "v1.0.0",
    ] {
      let text = DiagnosticReport.text(for: snapshot(version: rejected))
      #expect(text.contains("App: Ballast unknown\n"), "accepted \(rejected)")
    }
  }

  @Test func macOSVersionStaysStrict() {
    #expect(DiagnosticReport.text(for: snapshot(system: "15.2.0")).contains("macOS: 15.2.0\n"))
    #expect(DiagnosticReport.text(for: snapshot(system: "26")).contains("macOS: 26\n"))
    for rejected in ["15.2.0-rc.1", "15.2.0 (24C101)", "15.2.0 (7)", "15.2.0.1", "/Users/jdoe"] {
      #expect(
        DiagnosticReport.text(for: snapshot(system: rejected)).contains("macOS: unknown\n"),
        "accepted \(rejected)")
    }
  }

  @Test func troubleIsCountedByIdentityAndBounded() {
    // Two different apps both named Safari stay two owners; one window is counted once.
    let shared = TroubleState(
      unresponsive: [7: "Safari", 8: "Safari"],
      unresolved: [WindowID(pid: 7, number: 1): "Safari", WindowID(pid: 8, number: 1): "Safari"])
    let text = DiagnosticReport.text(for: snapshot(issues: [.shortcutConflicts], trouble: shared))
    #expect(
      text.hasSuffix(
        "Problems:\n  \(DiagnosticIssue.shortcutConflicts.rawValue)\n  Apps not responding: 2\n"
          + "  Windows that may still be hidden: 2\n"))
    #expect(!text.contains("Safari"))

    var many = TroubleState()
    for pid in Int32(1)...150 {
      many.unresponsive[pid] = "App"
      many.unresolved[WindowID(pid: pid, number: 1)] = "App"
    }
    let bounded = DiagnosticReport.text(for: snapshot(trouble: many))
    #expect(bounded.contains("Apps not responding: more than 99\n"))
    #expect(bounded.contains("Windows that may still be hidden: more than 99\n"))
    #expect(!bounded.contains("150"))
  }

  @Test func clearedTroubleLeavesNoProblem() {
    #expect(DiagnosticReport.text(for: snapshot()).hasSuffix("Problems:\n  none\n"))
  }

  @Test func offOrSuspendedAccessIsAProblemAndHidesTheStaleSession() {
    let trouble = TroubleState(
      unresponsive: [7: "Safari"], unresolved: [WindowID(pid: 7, number: 1): "Safari"])
    for access in [ManagerState.suspended, .needsPermission] {
      let text = DiagnosticReport.text(for: snapshot(access: access, trouble: trouble))
      #expect(text.contains("Live state: not available"))
      #expect(!text.contains("Windows: 2"))
      #expect(!text.contains("Problems:\n  none"))
      #expect(text.contains(DiagnosticIssue.accessibilityOff.rawValue))
      #expect(!text.contains("Apps not responding") && !text.contains("may still be hidden"))
    }
    let running = DiagnosticReport.text(for: snapshot(issues: [.accessibilityOff]))
    #expect(!running.contains(DiagnosticIssue.accessibilityOff.rawValue))
  }

  @Test func statesTheAllowlistedFacts() {
    let text = DiagnosticReport.text(for: snapshot())
    #expect(text.contains("App: Ballast 0.3.0 (7)"))
    #expect(text.contains("macOS: 15.2.0"))
    #expect(text.contains("Architecture: arm64"))
    #expect(text.contains("Accessibility: granted"))
    #expect(text.contains("built-in: 1512×982 at 0,0"))
    #expect(text.contains("external-1: 2560×1440 at 1512,0"))
    #expect(text.contains("Spaces: 2"))
    #expect(text.contains("App rules: 1"))
    #expect(text.contains("Windows: 2 (floating 1, hidden 1)"))
    #expect(text.contains("Space 1: grid, 1 window, shown"))
    // A layout Ballast does not define never prints its own text.
    #expect(text.contains("other ×1, stack ×1"))
    #expect(text.contains("Space 2: other, 1 window\n"))
  }

  @Test func missingDataSaysSoInsteadOfGuessing() {
    let text = DiagnosticReport.text(for: snapshot(spaces: false, displays: []))
    #expect(text.contains("Displays: not available"))
    #expect(text.contains("Live state: not available"))
    #expect(text.contains("Problems:\n  none"))
  }

  @Test func problemsAreNamedFromAClosedSet() {
    let text = DiagnosticReport.text(for: snapshot(issues: [.managementHeld]))
    #expect(text.contains(DiagnosticIssue.managementHeld.rawValue))
    #expect(!text.contains(DiagnosticIssue.editHeld.rawValue))
  }

  @Test func listsAtMostAFixedNumberOfSpaces() {
    var s = snapshot()
    let many = SpaceModel(names: (0..<50).map(String.init)).spaceOrder
    let spaces = many.map {
      SpaceSummary(id: $0, name: "n", screen: 1, shown: false, focused: false, layout: .stack)
    }
    s.session = .active(spaces: spaces, windows: [], trouble: TroubleState())
    let text = DiagnosticReport.text(for: s)
    #expect(text.contains("Space 32:"))
    #expect(!text.contains("Space 33:"))
    #expect(text.contains("… 18 more Spaces"))
  }
}

@Suite struct DiagnosticSaveTests {
  private func temporaryDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ballast-diagnostics-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  @Test func savesExactlyThePreviewedText() throws {
    let dir = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("report.txt")
    let text = DiagnosticReport.text(for: snapshot())
    #expect(DiagnosticReport.save(text, to: url) == .saved)
    #expect(try String(contentsOf: url, encoding: .utf8) == text)
  }

  @Test func cancellingWritesNothing() throws {
    let dir = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(DiagnosticReport.save("text", to: nil) == .cancelled)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
  }

  @Test func failedWriteReportsWithoutNamingThePathAndLeavesNothing() throws {
    let dir = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("missing-folder/report.txt")
    guard case .failed(let message) = DiagnosticReport.save("text", to: url) else {
      Issue.record("expected a failure")
      return
    }
    #expect(!message.contains(dir.path))
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
  }
}
