import BallastCore
import Foundation
import Testing

@Suite struct LaunchPolicyTests {
  /// Copies as `(pid, seconds after a fixed start)`; nil is a copy with no launch date.
  private func decide(_ ownPID: Int32, _ running: [(Int32, TimeInterval?)]) -> LaunchDecision {
    LaunchPolicy.decide(
      ownPID: ownPID,
      running: running.map { (pid: $0.0, launched: $0.1.map(Date.init(timeIntervalSince1970:))) }
    )
  }

  @Test func runsWhenAlone() {
    #expect(decide(42, []) == .run)
    #expect(decide(42, [(42, 10)]) == .run)
    #expect(decide(42, [(42, nil)]) == .run)
  }

  @Test func yieldsToTheManagerAlreadyRunning() {
    #expect(decide(42, [(7, 10), (42, 20)]) == .yield(to: 7))
    #expect(decide(42, [(99, 30), (42, 20), (7, 10)]) == .yield(to: 7))
  }

  @Test func launchDateOutranksPID() {
    #expect(decide(7, [(7, 20), (42, 10)]) == .yield(to: 42))
    #expect(decide(42, [(7, 20), (42, 10)]) == .run)
  }

  @Test func exactlyOneOfTwoSimultaneousCopiesRuns() {
    #expect(decide(1, [(1, 10), (2, 10)]) == .run)
    #expect(decide(2, [(1, 10), (2, 10)]) == .yield(to: 1))
  }

  @Test func yieldsWhenOwnPIDIsNotListed() {
    #expect(decide(42, [(9, 20), (7, 10)]) == .yield(to: 7))
  }

  // A directly run copy has no launch date and is not listed while it decides.
  @Test func newUndatedCopyYieldsToTheDatedManager() {
    #expect(decide(7, [(7, 10)]) == .run)  // the manager's view when it started
    #expect(decide(42, [(7, 10)]) == .yield(to: 7))  // the undated copy's view
  }

  @Test func newDatedCopyYieldsToTheUndatedManager() {
    #expect(decide(7, []) == .run)  // the undated manager's view when it started
    #expect(decide(42, [(7, nil), (42, 20)]) == .yield(to: 7))  // the dated copy's view
    #expect(decide(3, [(7, nil), (3, 20)]) == .yield(to: 7))
  }

  @Test func undatedCopiesAgreeByPID() {
    #expect(decide(42, [(9, nil), (7, nil)]) == .yield(to: 7))
    #expect(decide(7, [(9, nil), (7, nil)]) == .run)
    #expect(decide(9, [(9, nil), (7, nil)]) == .yield(to: 7))
  }

  @Test func bundleIdentifierIsStable() {
    #expect(AppIdentity.bundleIdentifier == "io.github.andyhite.ballast")
  }
}
