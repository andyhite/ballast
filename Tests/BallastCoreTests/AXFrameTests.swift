import ApplicationServices
import BallastCore
import Foundation
import Testing

private let frameID = WindowID(pid: 20, number: 1)
private let start = CGRect(x: -900, y: 50, width: 800, height: 500)

private func point(_ origin: CGPoint) -> AXValue {
  var origin = origin
  return AXValueCreate(.cgPoint, &origin)!
}

private func size(_ extent: CGSize) -> AXValue {
  var extent = extent
  return AXValueCreate(.cgSize, &extent)!
}

private func errorValue(_ error: AXError) -> AXValue {
  var error = error
  return AXValueCreate(.axError, &error)!
}

extension OwnerGateTests {
  @Test func malformedFramesNeverReachPlacement() {
    let gate = OwnerGate(clock: { 0 })
    let origin = point(start.origin)
    let extent = size(start.size)
    let replies: [[Any]] = [
      [], [origin], [origin, extent, extent], [NSNull(), extent], [origin, "500"],
      [extent, extent], [origin, origin], [origin, errorValue(.noValue)],
      [errorValue(.success), extent], [point(CGPoint(x: CGFloat.nan, y: 0)), extent],
      [origin, size(CGSize(width: -1, height: 2))],
    ]
    for reply in replies {
      let result = gate.readFrame(
        frameID.pid,
        copy: { _, _, out in
          out = reply as CFArray
          return .success
        },
        attribute: { _, _ in
          Issue.record("Malformed frames are not an unsupported bulk API")
          return .failure
        })
      #expect(result == .failure(.rejected))
    }
    #expect(gate.cooling.isEmpty)
  }

  @Test func unsupportedBulkReadsStartOverAndGateEachField() {
    for status in [AXError.notImplemented, .attributeUnsupported, .illegalArgument, .success] {
      let gate = OwnerGate(clock: { 0 })
      let trace = Recording().trace()
      var reads: [String] = []
      let result = trace.measure(.motion) {
        gate.readFrame(
          frameID.pid,
          copy: { _, _, out in
            out = [point(.zero), errorValue(.attributeUnsupported)] as CFArray
            return status
          },
          attribute: { name, out in
            reads.append(name)
            out = name == kAXPositionAttribute ? point(start.origin) : size(start.size)
            return .success
          })
      }
      #expect(result == .success(start))
      #expect(reads == [kAXPositionAttribute, kAXSizeAttribute])
      #expect(trace.counts.frameRead == 3)
    }
  }

  @Test func failedSingleReadsNeverReturnHalfAFrameOrRetryATimeout() {
    for failing in [kAXPositionAttribute, kAXSizeAttribute] {
      for status in [AXError.cannotComplete, .success] {
        let gate = OwnerGate(clock: { 0 })
        var reads: [String] = []
        let result = gate.readFrame(
          frameID.pid, copy: { _, _, _ in .notImplemented },
          attribute: { name, out in
            reads.append(name)
            if name == failing {
              out = NSNull()
              return status
            }
            out = point(start.origin)
            return .success
          })
        let timeout = status == .cannotComplete
        #expect(result == .failure(timeout ? .unresponsive : .rejected))
        #expect(gate.isAvailable(frameID.pid) == !timeout)
        #expect(reads.count == (failing == kAXPositionAttribute ? 1 : 2))
      }
    }
  }

  @Test func bulkTimeoutWinsOverOtherErrorsAndSuppressesFurtherRequests() {
    let timeout = errorValue(.cannotComplete)
    for reply: [Any] in [[], [timeout], [timeout, size(start.size)], [NSNull(), timeout]] {
      let gate = OwnerGate(clock: { 0 })
      var copies = 0
      for _ in 0..<2 {
        let result = gate.readFrame(
          frameID.pid,
          copy: { _, _, out in
            copies += 1
            out = reply as CFArray
            return reply.isEmpty ? .cannotComplete : .success
          },
          attribute: { _, _ in
            Issue.record("Timeout must not trigger fallback")
            return .success
          })
        #expect(result == .failure(.unresponsive))
      }
      #expect(copies == 1)
      #expect(gate.cooling == [frameID.pid])
    }
  }

  @Test func resizeInterruptionStopsBeforeCorrectionButRestoresEnhancedUI() {
    for timeout in [false, true] {
      let epoch = DisplayEpoch()
      let gate = OwnerGate(clock: { 0 })
      var messages: [String] = []
      let result = gate.withoutEnhancedUI(
        frameID.pid,
        set: { enabled in
          messages.append(enabled ? "restore" : "disable")
          return .success
        },
        write: {
          gate.writeFrame(
            frameID.pid, target: start.insetBy(dx: 10, dy: 10), current: start, epoch: epoch
          ) { name, _ in
            messages.append(name)
            if name == kAXSizeAttribute {
              if timeout { return .cannotComplete }
              epoch.issue()
            }
            return .success
          }
        })
      #expect(messages == ["disable", kAXPositionAttribute, kAXSizeAttribute, "restore"])
      guard case .failure(let error) = result else {
        Issue.record("Move succeeded")
        return
      }
      #expect(error == (timeout ? .unresponsive : .rejected))
      #expect(gate.isAvailable(frameID.pid) == !timeout)
    }
  }
}

/// Script only the owner's replies. The gate submits and counts the actual frame messages.
private final class FrameOwner: ConcealClient {
  let gate = OwnerGate(clock: { 0 })
  var frame = start
  var minimumWidth: CGFloat = 0
  var timeoutOnRead: Int?
  var reads = 0
  var writes: [String] = []

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> { .success(false) }
  func isAvailable(_ pid: Int32) -> Bool { gate.isAvailable(pid) }

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    gate.readFrame(
      window.pid,
      copy: { names, _, out in
        #expect(names as? [String] == [kAXPositionAttribute, kAXSizeAttribute])
        reads += 1
        let extent = reads == timeoutOnRead ? errorValue(.cannotComplete) : size(frame.size)
        out = [point(frame.origin), extent] as CFArray
        return .success
      },
      attribute: { _, _ in
        Issue.record("Unexpected single read")
        return .failure
      })
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    gate.writeFrame(window.pid, target: target, current: current, epoch: DisplayEpoch()) {
      name, value in
      writes.append(name)
      if name == kAXPositionAttribute {
        #expect(AXValueGetValue(value, .cgPoint, &frame.origin))
      } else {
        #expect(AXValueGetValue(value, .cgSize, &frame.size))
        frame.size.width = max(frame.width, minimumWidth)
        frame.origin.y += 10  // Sizing shifts the origin until the correction arrives.
      }
      return .success
    }
  }
}

extension FrameApplierTests {
  @Test func countsFrameMessagesThroughReadApplyAndVerification() {
    let position = kAXPositionAttribute
    let resize = kAXSizeAttribute
    let smaller = CGRect(origin: start.origin, size: CGSize(width: 500, height: 400))
    let cases: [(CGRect, [String])] = [
      (smaller, [resize, position]), (start.offsetBy(dx: 1, dy: 0), [position]),
      (smaller.offsetBy(dx: 1200, dy: 0), [position, resize, position]), (start, []),
    ]
    for (goal, writes) in cases {
      let owner = FrameOwner()
      let trace = Recording().trace()
      var applier = FrameApplier()
      var report = FrameReport()
      trace.measure(.motion) {
        let current = applier.read([frameID], client: owner, report: &report)
        applier.apply(
          [WindowFrame(frameID, goal)], current: current, now: 0, client: owner, report: &report)
      }
      #expect(report.outcomes[frameID] == (writes.isEmpty ? .unchanged : .moved))
      #expect(owner.frame == goal)
      #expect(owner.writes == writes)
      #expect(owner.reads == (writes.isEmpty ? 1 : 2))
      #expect(trace.counts.frameRead == owner.reads)
      #expect(trace.counts.frameWrite == writes.count)
    }
  }

  @Test func clampedRetriesUseTheLastVerifiedOriginAndStopOnTimeout() {
    let goal = CGRect(x: 80, y: 50, width: 300, height: 500)
    for timeout in [false, true] {
      let owner = FrameOwner()
      owner.minimumWidth = 400
      if timeout { owner.timeoutOnRead = 2 }
      var applier = FrameApplier()
      var report = FrameReport()
      applier.apply(
        [WindowFrame(frameID, goal)], current: [frameID: start], now: 0, client: owner,
        report: &report)
      let attempts = timeout ? 2 : FrameApplier.maxAttempts
      let pair = [kAXSizeAttribute, kAXPositionAttribute]
      let corrections = Array(repeating: pair, count: attempts).flatMap { $0 }
      #expect(owner.writes == [kAXPositionAttribute] + corrections)
      #expect(owner.reads == attempts)
      if timeout {
        #expect(report.outcomes[frameID] == .failed(.unresponsive))
        #expect(applier.learnedMinimums.isEmpty)
      } else {
        #expect(report.outcomes[frameID] == .clamped(owner.frame))
        #expect(applier.learnedMinimums[frameID]?.width == 400)
      }
    }
  }
}

extension ConcealerTests {
  @Test func timedOutParkingReadbackKeepsRestoreUntilVerified() {
    let owner = FrameOwner()
    owner.timeoutOnRead = 2
    var concealer = Concealer()
    let result = concealer.conceal(frameID, screens: [ScreenAreaTests.left], client: owner)
    #expect(result == .failure(.frame(.unresponsive)))
    #expect(owner.reads == 2)
    #expect(owner.writes == [kAXPositionAttribute])
    #expect(concealer.concealed[frameID]?.method == .unverified)
    #expect(concealer.concealed[frameID]?.restore == start)
  }
}
