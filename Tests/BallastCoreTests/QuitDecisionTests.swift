import BallastCore
import Testing

struct QuitDecisionTests {
  @Test func noAccessWithPossibleHides() {
    var phase = ExitPhase.idle
    guard case .confirm(let text) = phase.finish(hidden: nil, mayHaveRecords: true) else {
      Issue.record("Expected a choice before quitting")
      return
    }
    #expect(text.contains("Accessibility"))
    #expect(text.contains("reopen Ballast"))
    let cancelled = phase.confirm(quitAnyway: false)
    #expect(!cancelled)
    #expect(phase == .idle)
    _ = phase.finish(hidden: nil, mayHaveRecords: true)
    let confirmed = phase.confirm(quitAnyway: true)
    #expect(confirmed)
    #expect(phase == .ready)
  }

  @Test func failedRestorationNamesEveryWindow() {
    var phase = ExitPhase.menuRestore
    let windows = ["Editor #3", "Browser #7"]
    guard case .notify(let text) = phase.finish(hidden: windows, mayHaveRecords: false) else {
      Issue.record("Expected a warning before exit")
      return
    }
    for window in windows { #expect(text.contains(window)) }
    #expect(phase == .ready)
  }

  @Test func cleanQuitIsSilent() {
    var phase = ExitPhase.idle
    let noRecords = phase.finish(hidden: nil, mayHaveRecords: false)
    #expect(noRecords == .exit)
    phase = .menuRestore
    let restored = phase.finish(hidden: [], mayHaveRecords: true)
    #expect(restored == .exit)
  }

  @Test func systemAlwaysGetsAReply() {
    for hidden: [String]? in [nil, [], ["Editor"]] {
      var phase = ExitPhase.systemRestore
      let decision = phase.finish(hidden: hidden, mayHaveRecords: true)
      #expect(decision == .reply)
      #expect(phase == .ready)
    }
  }
}
