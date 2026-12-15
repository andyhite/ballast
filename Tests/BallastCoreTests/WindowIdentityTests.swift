import ApplicationServices
import Foundation
import Testing

@testable import BallastCore

struct WindowIdentityTests {
  private let pid: Int32 = 42
  private func gate() -> OwnerGate { OwnerGate(clock: { 0 }) }
  private func answering(_ error: AXError, _ value: UInt32 = 0) -> WindowIdentity<String> {
    WindowIdentity { _, number in
      number = value
      return error
    }
  }

  @Test func presentLookupIdentifiesTheWindow() {
    let gate = gate()
    let identity = answering(.success, 7)
    #expect(identity.isAvailable)
    #expect(identity.number(of: "w", owner: pid, gate: gate) == 7)
  }

  @Test func absentLookupIdentifiesNothingAndNeverCoolsTheOwnerDown() {
    let gate = gate()
    let identity = WindowIdentity<String>(nil)
    #expect(!identity.isAvailable)
    #expect(identity.number(of: "w", owner: pid, gate: gate) == nil)
    #expect(gate.isAvailable(pid))
    #expect(answering(.success, 7).number(of: "w", owner: pid, gate: gate) == 7)
  }

  @Test func failedLookupAndZeroNumberIdentifyNothingAndKeepTheOwnerAvailable() {
    let gate = gate()
    for identity in [answering(.failure), answering(.invalidUIElement), answering(.success, 0)] {
      #expect(identity.number(of: "w", owner: pid, gate: gate) == nil)
      #expect(gate.isAvailable(pid))
    }
  }

  @Test func timeoutCoolsTheOwnerDownWithoutLosingTheCapability() {
    let gate = gate()
    let timeout = answering(.cannotComplete)
    #expect(timeout.number(of: "w", owner: pid, gate: gate) == nil)
    #expect(timeout.isAvailable)
    #expect(!gate.isAvailable(pid))
    // The cooling owner is not asked, so even a lookup that would answer gives nothing.
    #expect(answering(.success, 7).number(of: "w", owner: pid, gate: gate) == nil)
  }

  @Test func unidentifiableWindowsHoldWithoutTouchingTheRecoveryState() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RecoveryStore(url: dir.appending(path: "recovery.json"))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let damaged = Data("{ not json".utf8)
    try damaged.write(to: store.url)
    #expect(SessionStart.resume(store, identifies: false) == .hold(SessionStart.unidentifiable))
    #expect(try Data(contentsOf: store.url) == damaged)
  }
}
