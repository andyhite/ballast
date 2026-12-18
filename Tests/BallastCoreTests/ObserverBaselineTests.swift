import ApplicationServices
import BallastCore
import Foundation
import Testing

@Suite struct ObserverBaselineTests {
  /// One worker turn. The letters denote workspace activation and AX focus, respectively.
  @Test(arguments: ["AX", "XA", "AXXXA", "A", "X"])
  func pairedFocus(_ events: String) throws {
    var (session, desktop) = try SpaceTransitionTests().start()
    let target = WindowID(pid: 10, number: 2)
    let updates = ObserverUpdates<WindowID?, Int>()
    var discovery = WindowDiscovery<Int>()
    var routes = NativeTabRouting<Int>(pid: target.pid)
    let listed = discovery.windows(
      listed: [target.number], direct: nil, ownPID: 1, identify: { _ in target },
      candidate: { id, _ in
        WindowCandidate(id: id, role: "AXWindow", subrole: "AXStandardWindow")
      },
      confirmed: { _, _ in true })
    let bars = discovery.tabBars(
      for: Dictionary(uniqueKeysWithValues: listed), elements: { _, _ in [] },
      string: { _, _ in nil }, belongs: { _, _ in false })
    _ = routes.reconcile(listed: [target], alive: [target]) { bars[$0] }
    let gate = OwnerGate(clock: { 0 })
    let client = GatedClient(desktop.client, gate: gate)
    let trace = InteractionTrace { _ in }
    var delivered: [WindowID?] = []
    var outline: CGRect?
    var probes = 0
    var frames = 0
    var validations = 0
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
    func refresh(_ sample: (WindowID, Int)?) {
      guard let id = sample?.0 ?? focused() else { return }
      frames += 1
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
    for event in events {
      trace.measure(.focus) {
        if event == "A" || steps.contains(.focus) { updates.requestFocus(from: target.pid) }
      }
    }
    updates.resolveFocus(
      known: { owner in
        guard let id = focused(), id.pid == owner, session.isPlainFocus(id),
          discovery.unchangedStandalone(
            id, element: id.number, routes: routes,
            children: {
              validations += 1
              return []
            })
        else { return nil }
        return (id, id.number)
      },
      focus: { id in
        _ = session.focus(id, desktop: desktop)
        updates.request()
      },
      discover: { owners in
        for pid in owners {
          let _: (AXError, [Int]?) = gate.windowList(pid) {
            $0 = [1, 2] as CFArray
            return .success
          }
        }
      }, refresh: refresh)
    updates.flush(
      snapshot: { session.model.focusTarget }, onChange: { delivered.append($0) },
      refreshFocus: { refresh(nil) })
    #expect(delivered == [target] && outline == desktop.client.frames[target])
    #expect(updates.activeWindow == target.number)
    #expect(trace.counts.list == 0 && trace.counts.read == 3)
    #expect(probes == 1 && frames == 1 && validations == 1)
    print(
      "baseline pairedFocus events=\(events) list=\(trace.counts.list) read=\(trace.counts.read) "
        + "focusProbes=\(probes) frames=\(frames) deliveries=\(delivered.count) "
        + "childChecks=\(validations)")
  }

  @Test(arguments: ["stationary", "moving", "delayed", "burst"])
  func dragBounds(_ workload: String) {
    let id = WindowID(pid: 1, number: 1)
    let frame = CGRect(x: 40, y: 20, width: 600, height: 400)
    let point = CGPoint(x: 100, y: 30)
    var drag = WindowDrag(
      window: id, start: frame.offsetBy(dx: -10, dy: 0), end: frame, pointer: point)
    var sampler = DragSampler()
    let start = ContinuousClock.now
    let trace = InteractionTrace { _ in }
    var lookups = 0
    var previews = 0
    var events = 0
    var caughtUp: Int?
    for tick in 0..<240 {
      let distance =
        switch workload {
        case "stationary": 0
        case "delayed": min(12, tick)
        default: tick
        }
      let pointer = CGPoint(x: point.x + CGFloat(distance), y: point.y)
      let offset = workload == "delayed" && tick < 32 ? 0 : distance
      let live = frame.offsetBy(dx: CGFloat(offset), dy: 0)
      // Four geometry notifications per tick, with the timer alternately first and last.
      for index in 0..<(workload == "burst" ? 5 : 1) {
        let notified = workload == "burst" && index != (tick.isMultiple(of: 2) ? 0 : 4)
        let now = start + .seconds(Double(tick) / 240) + .microseconds(index * 200)
        events += 1
        trace.measure(.drag) {
          let step = sampler.sample(
            drag, notified: notified, buttonDown: true, pointer: pointer, now: now
          ) { _ in
            lookups += 1
            return live
          }
          guard case .preview(let sample, let point) = step,
            drag.needsPreview(frame: sample, pointer: point, outline: WindowFrame(id, drag.end))
          else { return }
          drag.end = sample
          drag.pointer = point
          previews += 1
          if sample != frame && caughtUp == nil { caughtUp = tick }
        }
      }
      #expect(drag.pointer == pointer)
      if workload != "delayed" { #expect(drag.end == live) }
    }
    switch workload {
    case "stationary":
      #expect(previews == 0 && (1...32).contains(lookups))
    case "delayed":
      #expect((32...40).contains(caughtUp ?? -1))
      #expect(drag.end == frame.offsetBy(dx: 12, dy: 0) && lookups < 50)
    default:
      #expect(lookups == 240 && previews == 239)
    }
    #expect(trace.counts.read == 0)
    print(
      "baseline drag \(workload) events=\(events) bounds=\(lookups) previews=\(previews) "
        + "AX=\(trace.counts.read)")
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
