import BallastCore
import Testing

@Suite struct AppTroubleTests {
  @Test func healthyShowsNothingAndTroubleClearsWhenItsConditionEnds() {
    #expect(AppTrouble.notices(access: .running, unresponsive: [], unresolved: []).isEmpty)
    let stalled = AppTrouble.notices(access: .running, unresponsive: ["Safari"], unresolved: [])
    #expect(stalled.count == 1)
    // The app answered: back to healthy.
    #expect(AppTrouble.notices(access: .running, unresponsive: [], unresolved: []).isEmpty)
  }

  @Test func repeatedFailuresOfOneAppStayOneNotice() {
    let notices = AppTrouble.notices(
      access: .running, unresponsive: ["Safari", "Safari", "Safari"], unresolved: [])
    #expect(notices == ["Not responding: Safari. Ballast leaves it alone and retries by itself."])
  }

  @Test func unresponsiveAndUnresolvedShowTogetherEachWithItsOwnStep() {
    let notices = AppTrouble.notices(
      access: .running, unresponsive: ["Mail"], unresolved: ["Safari", "Safari", "Notes"])
    #expect(notices.count == 2)
    #expect(notices[0].hasPrefix("Not responding: Mail"))
    #expect(notices[1].hasPrefix("3 windows from Notes, Safari may still be hidden"))
    #expect(notices[1].hasSuffix("Choose Show All Windows."))
  }

  @Test func singularWindowAndLongListsAreShortened() {
    let one = AppTrouble.notices(access: .running, unresponsive: [], unresolved: ["Safari"])
    #expect(one == ["1 window from Safari may still be hidden. Choose Show All Windows."])
    let many = AppTrouble.notices(
      access: .running, unresponsive: ["E", "D", "C", "B", "A"], unresolved: [])
    #expect(many[0].hasPrefix("Not responding: A, B, C and 2 more."))
  }

  @Test func appsThatAreFineAreNeverNamed() {
    let notices = AppTrouble.notices(access: .running, unresponsive: ["Mail"], unresolved: [])
    #expect(!notices[0].contains("Safari"))
  }

  @Test func revokedOrMissingAccessLeavesPermissionGuidanceAsTheOnlyMessage() {
    for access in [ManagerState.needsPermission, .suspended] {
      #expect(
        AppTrouble.notices(access: access, unresponsive: ["Mail"], unresolved: ["Safari"]).isEmpty)
    }
  }
}
