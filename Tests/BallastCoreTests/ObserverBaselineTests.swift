import ApplicationServices
import BallastCore
import Foundation
import Testing

@Suite struct ObserverBaselineTests {
  /// A known standalone window: activation followed by AX focus in one publication turn.
  @Test func pairedFocus() throws {
    var (session, desktop) = try SpaceTransitionTests().start()
    let target = WindowID(pid: 10, number: 2)
    let updates = ObserverUpdates<WindowID?, WindowID>()
    let gate = OwnerGate(clock: { 0 })
    let client = GatedClient(desktop.client, gate: gate)
    let trace = InteractionTrace { _ in }
    var delivered: [WindowID?] = []
    var outline: CGRect?
    var probes = 0
    func focused() -> WindowID? {
      probes += 1
      let answer = gate.focusedWindow(
        systemWide: Int32(0), frontmost: { .success(nil) }, owner: { $0 },
        copy: { _, name in
          (.success, name == kAXFocusedApplicationAttribute ? target.pid : Int32(target.number))
        })
      guard case .success(let number?) = answer else { return nil }
      return WindowID(pid: target.pid, number: Int(number))
    }
    func refresh() {
      guard let id = focused() else { return }
      outline = FocusOutline.frame(
        of: .init(managed: true, frame: try? client.frame(of: id).get()))
    }
    guard
      case .application(let steps) = WindowNotification(
        kAXFocusedWindowChangedNotification, paused: false)
    else {
      Issue.record("Missing AX focus route")
      return
    }
    // Script only the listing, focus and frame probes, not tab discovery or rule attributes.
    for event in [[WindowNotification.Step.reconcile, .focus, .refreshOutline], steps] {
      trace.measure(.focus) {
        for step in event {
          switch step {
          case .reconcile:
            let (_, windows): (AXError, [Int]?) = gate.windowList(target.pid) {
              $0 = [1, 2] as CFArray
              return .success
            }
            #expect(windows?.contains(target.number) == true)
          case .focus:
            guard let id = focused() else { continue }
            _ = session.focus(id, desktop: desktop)
            updates.activeWindow = id
            updates.request()
          case .refreshOutline: refresh()
          default: break
          }
        }
      }
    }
    updates.flush(
      snapshot: { session.model.focusTarget }, onChange: { delivered.append($0) },
      refreshFocus: refresh)
    #expect(delivered == [target] && outline == desktop.client.frames[target])
    print(
      "baseline pairedFocus list=\(trace.counts.list) read=\(trace.counts.read) "
        + "focusProbes=\(probes) deliveries=\(delivered.count)")
  }

  @Test func stationaryDrag() {
    let id = WindowID(pid: 1, number: 1)
    let frame = CGRect(x: 40, y: 20, width: 600, height: 400)
    let point = CGPoint(x: 100, y: 30)
    let drag = WindowDrag(
      window: id, start: frame.offsetBy(dx: -10, dy: 0), end: frame, pointer: point)
    let outline = WindowFrame(id, frame)
    let trace = InteractionTrace { _ in }
    var lookups = 0
    var previews = 0
    for _ in 0..<240 {
      trace.measure(.drag) {
        let sample = drag.sample { _ in
          lookups += 1
          return frame
        }
        if drag.needsPreview(frame: sample, pointer: point, outline: outline) { previews += 1 }
      }
    }
    #expect(drag.canStart && previews == 0)
    #expect(
      drag.needsPreview(frame: frame.offsetBy(dx: 1, dy: 0), pointer: point, outline: outline))
    print("baseline stationaryDrag bounds=\(lookups) previews=\(previews) AX=\(trace.counts.read)")
  }

  /// The serial worker cannot run a queued command until the current poll returns.
  @Test func delayedBackgroundOwner() {
    var ms = 0
    let gate = OwnerGate(clock: { Double(ms) / 1000 })
    gate.logCooldown = { _ in }
    let updates = ObserverUpdates<Int, Int>()
    let poll = InteractionTrace { _ in }
    let command = InteractionTrace { _ in }
    let start = ContinuousClock.now
    var queuedAt = 0
    var queueDelay = 0
    var handled = false
    var age = ActionAgeGate()
    let mode = CFRunLoopMode(rawValue: "BallastDelayedOwner" as CFString)
    let loop = CFRunLoopGetCurrent()
    poll.measure(.notification) {
      updates.poll {
        for pid: Int32 in [1, 1, 2, 3] {
          _ = gate.askAX(pid) {
            if pid == 1 {
              queuedAt = ms
              let trace = command.measure(.shortcut) { InteractionTrace.enqueue() }
              CFRunLoopPerformBlock(loop, mode.rawValue) {
                queueDelay = ms - queuedAt
                InteractionTrace.execute(trace) {
                  age.run(
                    queuedAt: start + .milliseconds(queuedAt), now: start + .milliseconds(ms),
                    report: { _ in }
                  ) { handled = true }
                }
              }
            }
            ms += pid == 1 ? 300 : 10
            return .success
          }
        }
      }
    }
    CFRunLoopRunInMode(mode, 0, true)
    #expect(handled && gate.cooling == [1])
    #expect(poll.counts.read == 3 && command.counts.read == 0)
    print("baseline delayedOwner pollReads=\(poll.counts.read) scriptedQueueMS=\(queueDelay)")
  }
}
