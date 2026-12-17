import Synchronization

/// Orders display/sleep events (issued on the main thread) against the worker that applies them.
/// A pass is stale if a newer event was issued since it started, or any issued event is not yet applied.
package final class DisplayEpoch: Sendable {
  private let issuedGeneration = Atomic<UInt64>(0)
  private let appliedGeneration = Atomic<UInt64>(0)

  package init() {}

  @discardableResult
  package func issue() -> UInt64 {
    issuedGeneration.add(1, ordering: .sequentiallyConsistent).newValue
  }

  package var issued: UInt64 { issuedGeneration.load(ordering: .sequentiallyConsistent) }

  package func apply(_ generation: UInt64) {
    appliedGeneration.store(generation, ordering: .sequentiallyConsistent)
  }

  package var settling: Bool {
    issued != appliedGeneration.load(ordering: .sequentiallyConsistent)
  }

  package func stale(since start: UInt64) -> Bool { start != issued || settling }
}
