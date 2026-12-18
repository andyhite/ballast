import CoreFoundation
import Synchronization

/// Only command submission crosses threads. The timer and continuations run on the AX loop.
package final class ObservationSweep {
  private let loop: CFRunLoop
  private let mode: CFRunLoopMode
  private let pending = Atomic<Int>(0)
  package private(set) var running = false

  package init(loop: CFRunLoop, mode: CFRunLoopMode = .defaultMode) {
    self.loop = loop
    self.mode = mode
  }

  private func enqueue(_ block: @escaping () -> Void) {
    CFRunLoopPerformBlock(loop, mode.rawValue, block)
    CFRunLoopWakeUp(loop)
  }

  package func perform(_ block: @escaping () -> Void) {
    pending.add(1, ordering: .sequentiallyConsistent)
    enqueue { [self] in
      pending.subtract(1, ordering: .sequentiallyConsistent)
      block()
    }
  }

  /// Keep one finite roster even under steady input. A continuation goes behind queued commands
  /// but ahead of later arrivals, and always makes progress before yielding again.
  package func start<Owner, Snapshot>(
    owners: () -> [Owner], priority: (Owner) -> Bool, isCurrent: @escaping () -> Bool,
    poll: @escaping (Bool, () -> Void) -> Void, snapshot: @escaping () -> Snapshot,
    scan: @escaping (Owner, Snapshot) -> Void, finish: @escaping (Snapshot) -> Void
  ) {
    guard !running, isCurrent() else { return }
    running = true
    var first: ArraySlice<Owner> = []
    var later: ArraySlice<Owner> = []
    for owner in owners() {
      if priority(owner) {
        first.append(owner)
      } else {
        later.append(owner)
      }
    }
    var continuing = false
    func advance() {
      guard isCurrent() else {
        running = false
        return
      }
      poll(continuing) {
        // Never carry a WindowServer listing across a command or notification.
        let live = snapshot()
        while let owner = first.popFirst() ?? later.popFirst() {
          guard isCurrent() else { break }
          scan(owner, live)
          if pending.load(ordering: .sequentiallyConsistent) > 0 {
            continuing = true
            enqueue(advance)
            return
          }
        }
        if isCurrent() { finish(live) }
        running = false
      }
    }
    if pending.load(ordering: .sequentiallyConsistent) > 0 {
      enqueue(advance)
    } else {
      advance()
    }
  }
}
