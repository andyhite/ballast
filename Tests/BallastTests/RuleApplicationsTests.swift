import Foundation
import Testing

@testable import Ballast

@Suite struct RuleApplicationsTests {
  @Test func spotlightFilterKeepsOnlyTopLevelApps() {
    let output = """
      /Applications/Safari.app
      /Applications/Xcode.app/Contents/Applications/Instruments.app
      /Users/a/Library/Developer/Xcode/DerivedData/Build/Demo.app
      /Applications/Safari.app/Contents/Info.plist

      """
    #expect(
      RuleApplication.spotlightApplicationPaths(in: output) == ["/Applications/Safari.app"])
  }

  @Test func toolStillRunningAtTheDeadlineIsTerminated() {
    let start = Date()
    let output = RuleApplication.output(
      of: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], deadline: 0.2)
    #expect(output == nil)
    #expect(Date().timeIntervalSince(start) < 10)
  }

  @Test func toolThatExitsReturnsItsOutput() {
    let output = RuleApplication.output(
      of: URL(fileURLWithPath: "/bin/echo"), arguments: ["/Applications/A.app"], deadline: 10)
    #expect(output == "/Applications/A.app\n")
  }

  @Test func mergedDedupesByBundleIDSortsByNameAndMarksRunning() {
    let apps = RuleApplication.merged(
      running: [RuleApplication(id: "com.b", name: "Bravo", running: true, path: nil)],
      hidden: ["com.agent"],
      installed: [
        RuleApplication(id: "com.z", name: "Zulu", running: false, path: "/Applications/Z.app"),
        RuleApplication(id: "com.b", name: "Bravo", running: false, path: "/Applications/B.app"),
        RuleApplication(id: "com.agent", name: "Agent", running: false, path: nil),
        RuleApplication(id: "com.a", name: "alpha", running: false, path: "/Applications/A.app"),
      ])
    #expect(apps.map(\.id) == ["com.a", "com.b", "com.z"])
    #expect(apps.map(\.running) == [false, true, false])
  }
}
