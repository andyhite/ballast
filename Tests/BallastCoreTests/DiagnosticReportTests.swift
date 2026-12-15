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
  version: String = "0.3.0 (7)"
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
        space: ids[0], floating: true),
      WindowSummary(
        id: WindowID(pid: 43, number: 2), app: "SecretApp", title: "/Users/jdoe/Private",
        space: ids[1], concealed: true),
    ] : []
  return DiagnosticSnapshot(
    appVersion: version, systemVersion: "15.2.0", architecture: "arm64", accessibility: .running,
    displays: displays ?? [
      DisplayDescriptor(
        id: 11, isBuiltIn: true, frame: DisplayFrame(x: 0, y: 0, width: 1512, height: 982)),
      DisplayDescriptor(
        id: 12, isBuiltIn: false, frame: DisplayFrame(x: 1512, y: 0, width: 2560, height: 1440)),
    ], configuration: config, spaces: live, windows: windows, issues: issues)
}

@Suite struct DiagnosticReportTests {
  @Test func containsNoSeededSensitiveValue() {
    let text = DiagnosticReport.text(
      for: snapshot(issues: DiagnosticIssue.allCases))
    for secret in secrets { #expect(!text.contains(secret), "leaked \(secret)") }
    #expect(!text.contains("#123456"))
  }

  @Test func versionStringsCannotCarryPathsOrNames() {
    let text = DiagnosticReport.text(for: snapshot(version: "/Users/jdoe/Private\nhunter2"))
    #expect(!text.contains("/Users"))
    #expect(!text.contains("hunter2"))
    #expect(!text.contains("jdoe"))
    #expect(text.contains("App: Ballast unknown"))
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
    s.spaces = many.map {
      SpaceSummary(id: $0, name: "n", screen: 1, shown: false, focused: false, layout: .stack)
    }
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
