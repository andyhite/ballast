import CoreFoundation

/// Confined to the Accessibility run loop. Read the final snapshot once per turn.
package final class ObserverUpdates<State: Equatable, Element: Equatable> {
  private var previous: State?
  private var pending = false
  private var pendingTrace: InteractionTrace?
  private var explicit = false
  private var polling = false
  private var previousFocus: Element?
  package var activeWindow: Element?

  package init() {}

  package func poll(continuing: Bool = false, _ reconcile: () -> Void) {
    polling = true
    if !continuing { activeWindow = nil }
    InteractionTrace.interval(.poll, reconcile)
    polling = false
  }

  package func request() {
    pending = true
    pendingTrace = InteractionTrace.current
    // An action can finish a Space slide or resume observation with an identical snapshot.
    if !polling { explicit = true }
  }

  package func flush(snapshot: () -> State, onChange: (State) -> Void, refreshFocus: () -> Void) {
    guard pending else { return }
    pending = false
    let trace = pendingTrace
    pendingTrace = nil
    InteractionTrace.interval(.publication, using: trace) {
      deliver(snapshot: snapshot, onChange: onChange, refreshFocus: refreshFocus)
    }
  }

  private func deliver(snapshot: () -> State, onChange: (State) -> Void, refreshFocus: () -> Void) {
    let state = snapshot()
    let deliver = explicit || state != previous
    explicit = false
    // The active app can miss a focus notification even when the menu hasn't changed.
    let moved = activeWindow != previousFocus
    previousFocus = activeWindow
    if deliver {
      previous = state
      onChange(state)
    }
    if deliver || moved { refreshFocus() }
  }
}

package enum ObservationLoop {
  package static func timer(_ reconcile: @escaping () -> Void) -> CFRunLoopTimer {
    let interval: CFTimeInterval = 2
    let timer = CFRunLoopTimerCreateWithHandler(
      nil, CFAbsoluteTimeGetCurrent() + interval, interval, 0, 0
    ) { _ in reconcile() }!
    CFRunLoopTimerSetTolerance(timer, interval / 10)
    return timer
  }

  /// A source can end a turn without the loop going to sleep.
  package static func onTurnEnd(_ flush: @escaping () -> Void) -> CFRunLoopObserver {
    let activities: CFRunLoopActivity = [.beforeWaiting, .exit]
    return CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, 0) { _, _ in
      flush()
    }
  }
}
