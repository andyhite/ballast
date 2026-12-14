import BallastCore
import Testing

private let finderTab1 = WindowID(pid: 10, number: 101)
private let finderTab2 = WindowID(pid: 10, number: 102)
private let editorA = WindowID(pid: 20, number: 201)
private let editorB = WindowID(pid: 20, number: 202)

@Suite struct WindowClassifierTests {
  private func candidate(_ id: WindowID, _ role: String?, _ subrole: String?) -> WindowCandidate {
    WindowCandidate(id: id, role: role, subrole: subrole)
  }

  @Test func managesOnlyStandardWindowsOfOtherApps() {
    #expect(
      WindowClassifier.isManageable(candidate(editorA, "AXWindow", "AXStandardWindow"), ownPID: 1))
    for subrole in ["AXDialog", "AXSystemDialog", "AXFloatingWindow", "AXUnknown", nil] {
      #expect(!WindowClassifier.isManageable(candidate(editorA, "AXWindow", subrole), ownPID: 1))
    }
    #expect(!WindowClassifier.isManageable(candidate(editorA, "AXSheet", nil), ownPID: 1))
    // Ballast's own panels are never managed, even standard ones.
    #expect(
      !WindowClassifier.isManageable(candidate(editorA, "AXWindow", "AXStandardWindow"), ownPID: 20)
    )
  }
}

@Suite struct WindowTrackerTests {
  @Test func missedNotificationsReconcileWithoutDuplicates() {
    var tracker = WindowTracker()
    var model = SpaceModel(names: ["One"])
    let alive: Set = [editorA, editorB]
    // A created notification was missed; the periodic pass finds both windows once.
    model.apply(tracker.reconcile(pid: 20, listed: [editorA, editorB], alive: alive))
    // A late notification and further passes change nothing.
    for _ in 0..<3 {
      #expect(
        tracker.reconcile(pid: 20, listed: [editorB, editorA, editorA], alive: alive).isEmpty)
    }
    #expect(model.space(model.spaceOrder[0])?.windows == [editorA, editorB])
  }

  @Test func sameTitledWindowsAreDistinctByIdentity() {
    var tracker = WindowTracker()
    let delta = tracker.reconcile(pid: 20, listed: [editorA, editorB], alive: [editorA, editorB])
    #expect(delta.added == [editorA, editorB])
    #expect(tracker.windows == [editorA, editorB])
  }

  @Test func transientDisappearanceIsNotClosure() {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 10, listed: [finderTab1, finderTab2], alive: [finderTab1, finderTab2])
    // Switching tabs drops tab 2 from Accessibility while the window server still has it.
    for _ in 0..<5 {
      #expect(
        tracker.reconcile(pid: 10, listed: [finderTab1], alive: [finderTab1, finderTab2]).isEmpty)
    }
    #expect(tracker.windows == [finderTab1, finderTab2])
    #expect(tracker.listed == [finderTab1])
    // One pass missing from both, then back: still the same window, never re-added.
    #expect(tracker.reconcile(pid: 10, listed: [finderTab1], alive: [finderTab1]).isEmpty)
    #expect(
      tracker.reconcile(
        pid: 10, listed: [finderTab1, finderTab2], alive: [finderTab1, finderTab2]
      ).isEmpty)
    #expect(tracker.listed == [finderTab1, finderTab2])
  }

  @Test func closesAfterConsecutiveMissesFromTheWindowServer() {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 10, listed: [finderTab1, finderTab2], alive: [finderTab1, finderTab2])
    #expect(tracker.reconcile(pid: 10, listed: [finderTab1], alive: [finderTab1]).isEmpty)
    #expect(
      tracker.reconcile(pid: 10, listed: [finderTab1], alive: [finderTab1]).removed == [finderTab2])
    #expect(tracker.windows == [finderTab1])
    // An unreadable window list never counts as a miss.
    tracker.reconcile(pid: 10, listed: [finderTab1, finderTab2], alive: [finderTab1, finderTab2])
    for _ in 0..<5 {
      #expect(tracker.reconcile(pid: 10, listed: [finderTab1], alive: nil).isEmpty)
    }
    #expect(tracker.windows == [finderTab1, finderTab2])
  }

  @Test func unresponsiveAppNeverLosesWindows() {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 20, listed: [editorA], alive: [editorA])
    for _ in 0..<5 { #expect(tracker.reconcile(pid: 20, listed: nil, alive: []).isEmpty) }
    #expect(tracker.windows == [editorA])
  }

  @Test func otherAppsWindowsAreUntouched() {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 10, listed: [finderTab1], alive: [])
    for _ in 0..<3 { tracker.reconcile(pid: 20, listed: [], alive: []) }
    #expect(tracker.windows == [finderTab1])
  }

  @Test func quittingRemovesEveryWindowOfTheApp() {
    var tracker = WindowTracker()
    var model = SpaceModel(names: ["One"])
    model.apply(tracker.reconcile(pid: 10, listed: [finderTab1], alive: [finderTab1]))
    model.apply(tracker.reconcile(pid: 20, listed: [editorA, editorB], alive: [editorA, editorB]))
    let delta = tracker.retainApps([10])
    #expect(delta.removed == [editorA, editorB])
    model.apply(delta)
    #expect(model.space(model.spaceOrder[0])?.windows == [finderTab1])
    #expect(tracker.retainApps([10]).isEmpty)
  }
}

@Suite struct AccessGateTests {
  @Test func deniedPermissionNeverObserves() {
    var gate = AccessGate()
    gate.update(trusted: false)
    #expect(gate.start() == false)
    #expect(!gate.isObserving)
    #expect(gate.state == .needsPermission)
  }

  @Test func grantedPermissionWaitsForStart() {
    var gate = AccessGate()
    gate.update(trusted: true)
    #expect(gate.state == .ready)
    #expect(!gate.isObserving)
    #expect(gate.start() == true)
    #expect(gate.isObserving)
    #expect(gate.start() == false)
  }

  @Test func revocationSuspendsUntilRestarted() {
    var gate = AccessGate()
    gate.update(trusted: true)
    gate.start()
    gate.update(trusted: false)
    #expect(gate.state == .suspended)
    #expect(!gate.isObserving)
    #expect(gate.start() == false)
    gate.update(trusted: true)
    #expect(gate.state == .ready)
    #expect(!gate.isObserving)
    #expect(gate.start() == true)
  }

  @Test func pauseStopsUntilResumeAndRevocationNeedsPermission() {
    var gate = AccessGate()
    gate.update(trusted: true)
    #expect(gate.pause() == false)
    gate.start()
    #expect(gate.pause() == true)
    #expect(gate.state == .paused && !gate.isObserving)
    #expect(gate.start() == true)
    gate.pause()
    gate.update(trusted: false)
    #expect(gate.state == .needsPermission)
    #expect(gate.start() == false)
  }
}
