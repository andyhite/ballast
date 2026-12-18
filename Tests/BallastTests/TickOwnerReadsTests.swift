import ApplicationServices
import BallastCore
import Foundation
import Testing

@testable import Ballast

@Suite struct TickOwnerReadsTests {
  private let windows = (1...5).map { WindowID(pid: 77, number: $0) }
  private let start = CGRect(x: 0, y: 0, width: 400, height: 300)
  private let goal = CGRect(x: 0, y: 0, width: 500, height: 300)

  private final class Owner: FrameClient {
    let gate = OwnerGate(clock: { 0 })
    let epoch = DisplayEpoch()
    var reads: TickOwnerReads?
    var frames: [WindowID: CGRect] = [:]
    var minimized: WindowID?
    var fullscreen: WindowID?
    var hidden: Bool? = false
    var enhanced: Bool? = false
    var toggles: [Bool] = []
    var writeStatus = AXError.success
    var enhancedReads = 0

    func isAvailable(_ pid: Int32) -> Bool { gate.isAvailable(pid) }

    func eligible(_ window: WindowID) -> Bool {
      guard gate.ask(window.pid, { .success(window == minimized) }) == .success(false) else {
        return false
      }
      func appHidden() -> Bool? { try? gate.ask(window.pid) { .success(hidden) }.get() }
      if reads?.isHidden(window.pid, read: appHidden) ?? (appHidden() == true) { return false }
      return gate.allowsDesktopPlacement(window, owner: \.pid) { id, value in
        value = NSNumber(value: id == fullscreen)
        return .success
      } == .success(true)
    }

    func frame(of window: WindowID) -> Result<CGRect, FrameError> {
      gate.readFrame(
        window.pid,
        copy: { _, _, reply in
          guard var frame = self.frames[window] else { return .invalidUIElement }
          reply =
            [
              AXValueCreate(.cgPoint, &frame.origin)!, AXValueCreate(.cgSize, &frame.size)!,
            ] as CFArray
          return .success
        }, attribute: { _, _ in .failure })
    }

    func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<
      Void, FrameError
    > {
      gate.writeWindowFrame(
        window.pid, target: target, current: current, epoch: epoch, reads: reads,
        readEnhanced: {
          self.gate.ask(window.pid) {
            self.enhancedReads += 1
            return .success(self.enhanced)
          }
        },
        setEnhanced: { enabled in
          self.toggles.append(enabled)
          return .success
        },
        set: { name, value in
          guard self.writeStatus == .success else { return self.writeStatus }
          var frame = self.frames[window]!
          if name == kAXSizeAttribute {
            #expect(AXValueGetValue(value, .cgSize, &frame.size))
          } else {
            #expect(AXValueGetValue(value, .cgPoint, &frame.origin))
          }
          self.frames[window] = frame
          return .success
        })
    }
  }

  private func begin(_ owner: Owner) -> FrameApplier {
    owner.frames = Dictionary(uniqueKeysWithValues: windows.map { ($0, start) })
    var motion = FrameApplier()
    var report = FrameReport()
    motion.apply(
      windows.map { WindowFrame($0, goal) }, current: owner.frames, now: 0,
      client: owner, report: &report, animated: true)
    return motion
  }

  @Test(arguments: [false, true])
  func fiveResizingSiblingsShareOnlyConfirmedOwnerReads(shared: Bool) {
    let owner = Owner()
    var motion = begin(owner)
    for now in [0.04, 0.2] {
      owner.reads = shared ? TickOwnerReads() : nil
      var report = FrameReport()
      let trace = InteractionTrace(record: { _ in })
      trace.measure(.motion) {
        motion.advance(now: now, client: owner, report: &report, canMove: owner.eligible)
      }
      let counts = trace.counts
      // Minimized and fullscreen per window; hidden and Enhanced UI per owner or per window.
      #expect(counts.read == (shared ? 12 : 20))
      #expect(counts.frameWrite == 10 && counts.frameRead == 5 && counts.write == 0)
      #expect(windows.allSatisfy { motion.applied($0) == owner.frames[$0] })
      let total = counts.read + counts.frameWrite + counts.frameRead
      print("resize5 shared=\(shared) t=\(now) AX=\(total)")
    }
    #expect(!motion.isAnimating && windows.allSatisfy { owner.frames[$0] == goal })
  }

  @Test func eligibilityIsPerWindowAndHiddenStateExpiresAfterOneTick() {
    let owner = Owner()
    var motion = begin(owner)
    owner.minimized = windows[1]
    owner.fullscreen = windows[3]
    owner.reads = TickOwnerReads()
    var report = FrameReport()
    motion.advance(now: 0.04, client: owner, report: &report, canMove: owner.eligible)
    #expect(report.writes == 3)
    #expect(owner.frames[windows[1]] == start && owner.frames[windows[3]] == start)
    let intermediate = owner.frames
    owner.hidden = true
    owner.reads = TickOwnerReads()
    motion.advance(now: 0.2, client: owner, report: &report, canMove: owner.eligible)
    #expect(!motion.isAnimating && owner.frames == intermediate)
  }

  @Test func unknownAnswersAndUnverifiedRestoresAreNotShared() throws {
    let owner = Owner()
    owner.reads = TickOwnerReads()
    owner.hidden = nil
    owner.enhanced = nil
    for window in windows {
      owner.frames[window] = start
      #expect(owner.eligible(window))
      try owner.setFrame(goal, current: start, of: window).get()
      owner.enhanced = true
    }
    #expect(owner.enhancedReads == 5)
    #expect(owner.toggles == [false, true, false, true, false, true, false, true])
    owner.hidden = true
    #expect(!owner.eligible(windows[0]))
  }

  @Test func failedWriteRestoresEnhancedUIBeforeCooldownSuppressesSiblings() {
    let owner = Owner()
    var motion = begin(owner)
    owner.reads = TickOwnerReads()
    owner.enhanced = true
    owner.writeStatus = .cannotComplete
    var report = FrameReport()
    motion.advance(now: 0.04, client: owner, report: &report, canMove: owner.eligible)
    #expect(owner.toggles == [false, true] && owner.enhancedReads == 1)
    #expect(report.count { $0 == .failed(.unresponsive) } == 5)
    #expect(!motion.isAnimating && owner.gate.cooling == [77])
  }
}
