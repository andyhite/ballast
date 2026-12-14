import BallastCore
import Testing

@Suite struct LaunchPolicyTests {
  @Test func runsWhenAlone() {
    #expect(LaunchPolicy.decide(ownPID: 42, runningPIDs: []) == .run)
    #expect(LaunchPolicy.decide(ownPID: 42, runningPIDs: [42]) == .run)
  }

  @Test func yieldsToTheManagerAlreadyRunning() {
    #expect(LaunchPolicy.decide(ownPID: 42, runningPIDs: [7, 42]) == .yield(to: 7))
    #expect(LaunchPolicy.decide(ownPID: 42, runningPIDs: [42, 7]) == .yield(to: 7))
  }

  @Test func yieldsToTheEarliestOfSeveral() {
    #expect(LaunchPolicy.decide(ownPID: 42, runningPIDs: [3, 9, 42]) == .yield(to: 3))
  }

  @Test func bundleIdentifierIsStable() {
    #expect(AppIdentity.bundleIdentifier == "io.github.andyhite.ballast")
  }
}
