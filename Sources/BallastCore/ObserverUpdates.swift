import CoreFoundation

/// Confined to the Accessibility run loop. Read the final snapshot once per turn.
package final class ObserverUpdates<State: Equatable, Element: Equatable> {
  private var previous: State?
  private var pending = false
  private var pendingTrace: InteractionTrace?
  private var explicit = false
  private var polling = false
  private var previousFocus: Element?
  private var focusOwners: [Int32] = []
  private var focusTrace: InteractionTrace?
  private var outlineCurrent = false
  package var activeWindow: Element?

  package init() {}

  /// Workspace activation and AX focus can describe the same change, in either order.
  package func requestFocus(from pid: Int32) {
    if !focusOwners.contains(pid) { focusOwners.append(pid) }
    focusTrace = InteractionTrace.current
  }

  /// Drain before commands as well as publication. Never carry a focus sample across turns.
  package func resolveFocus(
    known: (Int32) -> (WindowID, Element)?, focus: (WindowID) -> Void,
    discover: ([Int32]) -> Void, refresh: ((WindowID, Element)?) -> Void
  ) {
    guard !focusOwners.isEmpty else { return }
    InteractionTrace.interval(.focus, using: focusTrace) {
      if focusOwners.count == 1, let owner = focusOwners.first, let sample = known(owner) {
        activeWindow = sample.1
        focus(sample.0)
        refresh(sample)
      } else {
        discover(focusOwners)
        // Discovery or placement may have changed the foreground window or its host.
        refresh(nil)
      }
      outlineCurrent = true
    }
    focusOwners.removeAll(keepingCapacity: true)
    focusTrace = nil
  }

  package func poll(continuing: Bool = false, _ reconcile: () -> Void) {
    polling = true
    if !continuing { activeWindow = nil }
    InteractionTrace.interval(.poll, reconcile)
    polling = false
  }

  package func request() {
    outlineCurrent = false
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
    if !outlineCurrent && (deliver || moved) { refreshFocus() }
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
