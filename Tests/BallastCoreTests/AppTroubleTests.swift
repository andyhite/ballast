import BallastCore
import Testing

private func w(_ pid: Int32, _ number: Int) -> WindowID { WindowID(pid: pid, number: number) }

private func notices(
  _ owners: [Int32: String] = [:], _ windows: [WindowID: String] = [:],
  access: ManagerState = .running
) -> [String] {
  AppTrouble.notices(
    access: access, trouble: TroubleState(unresponsive: owners, unresolved: windows))
}

@Suite struct AppTroubleTests {
  @Test func healthyShowsNothingAndTroubleClearsWhenItsConditionEnds() {
    #expect(notices().isEmpty)
    #expect(notices([7: "Safari"]).count == 1)
    // The app answered: back to healthy.
    #expect(notices().isEmpty)
  }

  @Test func oneOwnerIsOneNoticeAndSharedNamesAreNamedOnce() {
    #expect(
      notices([7: "Safari", 8: "Safari"])
        == ["Not responding: Safari. Ballast leaves it alone and retries by itself."])
  }

  @Test func unresponsiveAndUnresolvedShowTogetherEachWithItsOwnStep() {
    let notices = notices([3: "Mail"], [w(7, 1): "Safari", w(8, 1): "Safari", w(9, 1): "Notes"])
    #expect(notices.count == 2)
    #expect(notices[0].hasPrefix("Not responding: Mail"))
    #expect(notices[1].hasPrefix("3 windows from Notes, Safari may still be hidden"))
    #expect(notices[1].hasSuffix("Quit and reopen Ballast to retry."))
  }

  @Test func singularWindowAndLongListsAreShortened() {
    #expect(
      notices([:], [w(7, 1): "Safari"])
        == ["1 window from Safari may still be hidden. Quit and reopen Ballast to retry."])
    let many = notices([1: "E", 2: "D", 3: "C", 4: "B", 5: "A"])
    #expect(many[0].hasPrefix("Not responding: A, B, C and 2 more."))
  }

  @Test func appsThatAreFineAreNeverNamed() {
    #expect(!notices([3: "Mail"])[0].contains("Safari"))
  }

  @Test func revokedOrMissingAccessLeavesPermissionGuidanceAsTheOnlyMessage() {
    for access in [ManagerState.needsPermission, .suspended] {
      #expect(notices([3: "Mail"], [w(7, 1): "Safari"], access: access).isEmpty)
    }
  }
}
