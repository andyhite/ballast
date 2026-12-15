import BallastCore
import Testing

@Suite struct OwnerGateTests {
  @Test func coolingListsOnlyTimedOutOwnersAndEmptiesWhenTheCooldownEnds() {
    var now = 0.0
    let gate = OwnerGate(clock: { now })
    _ = gate.ask(1) { Result<Void, FrameError>.failure(.unresponsive) }
    _ = gate.ask(2) { Result<Void, FrameError>.success(()) }
    #expect(gate.cooling == [1])
    now += OwnerGate.cooldown
    #expect(gate.cooling.isEmpty)
  }

  @Test func replacementOrTerminationEndsCooldownDespiteAnUnreadableStart() {
    var start: Double? = 1000
    let gate = OwnerGate(clock: { 0 }, started: { _ in start })
    _ = gate.ask(1) { Result<Void, FrameError>.failure(.unresponsive) }
    start = nil
    #expect(gate.cooling == [1])
    start = 2000
    #expect(gate.cooling.isEmpty)

    start = nil
    _ = gate.ask(1) { Result<Void, FrameError>.failure(.unresponsive) }
    #expect(gate.cooling == [1])
    gate.forget(1)
    #expect(gate.cooling.isEmpty)
  }

  @Test func readingCoolingNeverAsksAnOwner() {
    let gate = OwnerGate(clock: { 0 })
    _ = gate.ask(1) { Result<Void, FrameError>.failure(.unresponsive) }
    var asked = false
    _ = gate.cooling
    _ = gate.ask(1) {
      asked = true
      return Result<Void, FrameError>.success(())
    }
    #expect(!asked)
  }
}
