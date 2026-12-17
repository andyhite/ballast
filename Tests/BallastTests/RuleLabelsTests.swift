import Testing

@testable import Ballast

@Suite struct RuleLabelsTests {
  @Test func applicationValueUsesNameThenBundleFallbackOrNone() {
    let app = RuleApplication(id: "com.a", name: "Alpha", running: true, path: nil)
    #expect(RuleLabels.application(app, selection: app.id) == "Alpha")
    #expect(RuleLabels.application(nil, selection: "com.gone") == "com.gone")
    #expect(RuleLabels.application(nil, selection: "") == "None")
  }

  @Test func windowValueMatchesVisibleLabel() {
    #expect(RuleLabels.window(example: "Inbox", hasMatch: true) == "Inbox")
    #expect(RuleLabels.window(example: nil, hasMatch: true) == "Custom Match")
    #expect(RuleLabels.window(example: nil, hasMatch: false) == "All Windows")
  }
}
