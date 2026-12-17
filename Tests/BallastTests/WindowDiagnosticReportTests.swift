import BallastCore
import Testing

@testable import Ballast

@Suite struct WindowDiagnosticReportTests {
  @Test func onlyUserMessagesIncludeNames() throws {
    let model = SpaceModel(names: ["Client X"])
    let space = try #require(model.space(model.focusedSpace))
    let window = WindowID(pid: 42, number: 7)
    #expect(ReportAudience.log.space(space) == space.id.description)
    #expect(ReportAudience.log.window(window, app: "Secret") == "pid 42 #7")
    #expect(ReportAudience.user.space(space) == "Client X")
    #expect(ReportAudience.user.window(window, app: "Secret") == "Secret #7")
  }
}
