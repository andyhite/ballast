import BallastCore
import Testing

private typealias Action = ManagementLifecycle.Action
private let exits: [ExitPhase] = [.idle, .menuRestore, .systemRestore, .ready]

/// The actions available between updates. A hold clears a pause, and a pause needs a
/// previously trusted session, so neither can occur on a never-trusted paused launch.
private struct Row {
  let access: ManagerState
  let mode: TilingMode
  let hold: String?
  let trustChange: Action
  let toggle: Action
  let retry: Action
  let request: Action
  let resume: Action

  static let all: [Row] = [
    .init(.needsPermission, .active, nil, .start, .none, .none, .checkRecords, .none),
    .init(.needsPermission, .active, "held", .none, .none, .none, .checkRecords, .none),
    .init(.running, .active, nil, .stop, .pause, .retryActive, .restoreActive, .start),
    .init(.running, .active, "held", .stop, .none, .none, .checkRecords, .none),
    .init(.running, .restoring, nil, .shortcuts, .none, .none, .restorePaused, .shortcuts),
    .init(
      .running, .paused(["old"]), nil, .shortcuts, .resume(.paused(["old"])), .retryPaused,
      .restorePaused, .shortcuts),
    .init(.suspended, .active, nil, .start, .none, .none, .checkRecords, .none),
    .init(.suspended, .active, "held", .none, .none, .none, .checkRecords, .none),
    .init(.suspended, .restoring, nil, .shortcuts, .none, .none, .checkRecords, .shortcuts),
    .init(.suspended, .paused(["old"]), nil, .shortcuts, .none, .none, .checkRecords, .shortcuts),
  ]

  init(
    _ access: ManagerState, _ mode: TilingMode, _ hold: String?, _ trustChange: Action,
    _ toggle: Action, _ retry: Action, _ request: Action, _ resume: Action
  ) {
    self.access = access
    self.mode = mode
    self.hold = hold
    self.trustChange = trustChange
    self.toggle = toggle
    self.retry = retry
    self.request = request
    self.resume = resume
  }

  enum Stage: CaseIterable { case idle, deferred, restoring, cancelled, installing }

  func session(_ stage: Stage, _ exit: ExitPhase) -> ManagementLifecycle {
    var session = ManagementLifecycle()
    if access != .needsPermission { _ = session.handle(.trust(true)) }
    if stage == .deferred {
      _ = session.handle(.updateRequested, holdReason: hold)
      _ = session.handle(.updateRestored(.noAccess), holdReason: hold)
    }
    if mode != .active { _ = session.handle(.toggle) }
    if case .paused(let kept) = mode { _ = session.handle(.pauseFinished(kept)) }
    if access == .suspended { _ = session.handle(.trust(false)) }
    if stage != .idle && stage != .deferred {
      _ = session.handle(.updateRequested, holdReason: hold)
      if stage == .cancelled { _ = session.handle(.updateCancelled) }
      if stage == .installing { _ = session.handle(.updateRestored(.shown)) }
    }
    session.exit = exit
    return session
  }
}

@Suite struct ManagementLifecycleTests {
  @Test func fullScreenSuspendsWithoutRestoringParkedWindows() {
    var session = ManagementLifecycle()
    #expect(session.handle(.trust(true)) == .start)
    #expect(session.handle(.nativeFullScreen(true)) == .suspend)
    #expect(session.tiling == .active)
    #expect(session.tracksLive)
    #expect(!session.managing(holdReason: nil))
    #expect(!session.canToggle(holdReason: nil))
    #expect(session.handle(.toggle) == .none)
    #expect(session.handle(.reloaded) == .none)
    #expect(session.handle(.nativeFullScreen(true)) == .none)
    #expect(session.handle(.nativeFullScreen(false)) == .start)
    #expect(session.managing(holdReason: nil))
    #expect(session.handle(.nativeFullScreen(false)) == .none)
  }

  @Test func launchInFullScreenWaitsForDesktopAndPermission() {
    var session = ManagementLifecycle()
    _ = session.handle(.nativeFullScreen(true))
    #expect(session.handle(.trust(true)) == .none)
    #expect(session.handle(.nativeFullScreen(false)) == .start)
    #expect(session.handle(.nativeFullScreen(true)) == .suspend)
    #expect(session.handle(.trust(false)) == .stop)
    _ = session.handle(.nativeFullScreen(false))
    #expect(!session.managing(holdReason: nil))
    #expect(session.handle(.trust(true)) == .start)
  }

  @Test func fullScreenPreservesManualPause() {
    var session = ManagementLifecycle()
    _ = session.handle(.trust(true))
    _ = session.handle(.toggle)
    _ = session.handle(.pauseFinished(["Editor"]))
    #expect(session.handle(.nativeFullScreen(true)) == .shortcuts)
    #expect(!session.canToggle(holdReason: nil))
    #expect(session.handle(.nativeFullScreen(false)) == .shortcuts)
    #expect(session.canToggle(holdReason: nil))
    #expect(session.tiling == .paused(["Editor"]))
  }

  @Test func transitions() {
    for row in Row.all {
      for stage in Row.Stage.allCases {
        for exit in exits { check(row, stage, exit) }
      }
    }
  }

  private func check(_ row: Row, _ stage: Row.Stage, _ exit: ExitPhase) {
    let session = row.session(stage, exit)
    let context = Comment(rawValue: "\(row), \(stage), \(exit)")
    let available = exit == .idle && (stage == .idle || stage == .deferred)
    let trusted = row.access == .running
    #expect(session.gate.state == row.access && session.tiling == row.mode, context)
    #expect(session.tracksLive == (available && (trusted || row.mode != .active)), context)
    #expect(session.canToggle(holdReason: row.hold) == (available && row.toggle != .none), context)

    // Each event starts from the same snapshot, including late or repeated callbacks.
    @discardableResult
    func apply(_ event: ManagementLifecycle.Event, _ expected: Action) -> ManagementLifecycle {
      var next = session
      let action = next.handle(event, holdReason: row.hold)
      #expect(action == expected, "\(event): \(row), \(stage), \(exit)")
      return next
    }
    let changed = apply(.trust(!trusted), available ? row.trustChange : .none)
    #expect(changed.gate.isObserving != trusted && changed.tiling == row.mode, context)
    apply(.trust(trusted), .none)
    let toggled = apply(.toggle, available ? row.toggle : .none)
    let retried = apply(.retry, available ? row.retry : .none)
    if available && row.toggle != .none {
      #expect(toggled.tiling == (row.mode == .active ? .restoring : .active), context)
      #expect(retried.tiling == (row.mode == .active ? .active : .restoring), context)
    } else {
      #expect(toggled.tiling == row.mode && retried.tiling == row.mode, context)
    }
    let paused = apply(
      .pauseFinished(["new"]), row.mode == .restoring && exit == .idle ? .shortcuts : .none)
    #expect(paused.tiling == (row.mode == .restoring ? .paused(["new"]) : row.mode), context)
    let held = apply(.hold("why"), .hold("why"))
    #expect(held.tiling == .active && held.update == session.update, context)
    apply(.reloaded, available && row.resume == .start ? .start : .none)
    apply(.restoreHidden, exit == .idle && trusted && row.hold != nil ? .restoreRecorded : .none)

    let requested = apply(.updateRequested, available ? row.request : .none)
    #expect(
      requested.update.phase == (available ? .restoring(cancelled: false) : session.update.phase),
      context)
    let resume: Action = exit == .idle ? row.resume : .none
    let cancelled = apply(.updateCancelled, stage == .installing ? resume : .none)
    let pending = stage == .restoring || stage == .cancelled
    #expect(cancelled.update.phase == (pending ? .restoring(cancelled: true) : .idle), context)
    let install: Action = exit == .idle && stage == .restoring ? .install : .none
    let shown = apply(.updateRestored(.shown), stage == .cancelled ? resume : install)
    if stage == .restoring { #expect(shown.update.phase == .installing, context) }
    if stage == .cancelled { #expect(shown.update.phase == .idle, context) }
    for result in [UpdateRelaunch.Restoration.hidden(["new"]), .noAccess, .held("why")] {
      let next = apply(.updateRestored(result), pending ? resume : .none)
      if stage == .restoring { #expect(next.update.deferral != nil, context) }
      if stage == .cancelled { #expect(next.update.phase == .idle, context) }
    }
    let restored = apply(.pausedForUpdate(["new"]), pending ? resume : .none)
    let replaced = pending && row.mode != .active
    #expect(restored.tiling == (replaced ? .paused(["new"]) : row.mode), context)
  }

  @Test func trustLostDuringPauseAndRegainedWhilePaused() {
    var session = ManagementLifecycle()
    #expect(session.handle(.trust(true)) == .start)
    #expect(session.handle(.toggle) == .pause)
    #expect(session.handle(.trust(false)) == .shortcuts)
    #expect(session.handle(.pauseFinished(["Editor"])) == .shortcuts)
    #expect(session.handle(.trust(true)) == .shortcuts)
    #expect(session.handle(.toggle) == .resume(.paused(["Editor"])))
  }

  @Test func cancelledUpdateWhilePausedWaitsForTheWorker() {
    var session = ManagementLifecycle()
    _ = session.handle(.trust(true))
    _ = session.handle(.toggle)
    _ = session.handle(.pauseFinished(["Editor"]))
    #expect(session.handle(.updateRequested) == .restorePaused)
    #expect(session.handle(.updateCancelled) == .none)
    #expect(session.handle(.toggle) == .none)
    #expect(session.handle(.pausedForUpdate([])) == .shortcuts)
    #expect(session.update.phase == .idle && session.tiling == .paused([]))
  }

  @Test(arguments: [false, true], [false, true])
  func trustLostAroundUpdateRestore(cancelled: Bool, revokeBeforeCallback: Bool) {
    var session = ManagementLifecycle()
    #expect(session.handle(.trust(true)) == .start)
    #expect(session.managing(holdReason: nil))
    #expect(session.handle(.updateRequested) == .restoreActive)
    // The controller refreshes bars here, before either callback can arrive.
    #expect(!session.managing(holdReason: nil))
    if revokeBeforeCallback { #expect(session.handle(.trust(false)) == .none) }
    if cancelled { #expect(session.handle(.updateCancelled) == .none) }
    let restored = session.handle(.updateRestored(.hidden(["Editor"])))
    #expect(restored == (revokeBeforeCallback ? .none : .start))
    #expect((session.update.deferral != nil) == !cancelled)
    if !revokeBeforeCallback { #expect(session.handle(.trust(false)) == .stop) }
    #expect(session.handle(.trust(false)) == .none)
    #expect(!session.managing(holdReason: nil))
    #expect(session.handle(.trust(true)) == .start)
    #expect(session.handle(.trust(true)) == .none)
    #expect(session.managing(holdReason: nil))
  }

  @Test func holdDuringUpdatePreventsRestartUntilRepair() {
    var session = ManagementLifecycle()
    _ = session.handle(.trust(true))
    #expect(session.handle(.updateRequested) == .restoreActive)
    #expect(session.handle(.hold("unreadable")) == .hold("unreadable"))
    #expect(session.handle(.updateRestored(.held("unreadable")), holdReason: "unreadable") == .none)
    #expect(session.update.deferral?.contains("unreadable") == true)
    #expect(session.handle(.reloaded) == .start)
  }

  @Test(arguments: [false, true])
  func grantAroundCancelledQuit(duringAlert: Bool) {
    var session = ManagementLifecycle()
    #expect(session.requestQuit(system: false, trusted: false) == .finish)
    guard case .confirm = session.exit.finish(hidden: nil, mayHaveRecords: true) else {
      Issue.record("Expected a quit confirmation")
      return
    }
    if duringAlert {
      #expect(session.handle(.trust(true)) == .none)
      #expect(session.handle(.trust(true)) == .none)
    }
    var quitting = session
    _ = quitting.exit.confirm(quitAnyway: true)
    #expect(quitting.handle(.trust(true)) == .none)
    #expect(!quitting.managing(holdReason: nil))

    _ = session.exit.confirm(quitAnyway: false)
    if !duringAlert { #expect(session.handle(.trust(false)) == .none) }
    #expect(session.handle(.trust(true)) == .start)
    #expect(session.handle(.trust(true)) == .none)
    #expect(session.managing(holdReason: nil))
  }

  @Test func cancelledQuitUsesCurrentTrustAndRestartsOnlyIfStopped() {
    var session = ManagementLifecycle()
    #expect(session.handle(.trust(true)) == .start)
    for restoring in [false, true] {
      var menu = session
      let action = menu.requestQuit(system: false, trusted: restoring)
      #expect(action == (restoring ? .restore : .finish))
      _ = menu.exit.finish(hidden: nil, mayHaveRecords: true)
      #expect(menu.handle(.trust(false)) == .none)
      var revoked = menu
      _ = revoked.exit.confirm(quitAnyway: false)
      #expect(revoked.handle(.trust(false)) == .stop)
      #expect(revoked.handle(.trust(false)) == .none)

      #expect(menu.handle(.trust(true)) == .none)
      _ = menu.exit.confirm(quitAnyway: false)
      #expect(menu.handle(.trust(true)) == (restoring ? .start : .none))
      #expect(menu.handle(.trust(true)) == .none)
    }
  }

  @Test func updateCancelledDuringQuitWaitsForCancel() {
    var session = ManagementLifecycle()
    #expect(session.handle(.trust(true)) == .start)
    #expect(session.handle(.updateRequested) == .restoreActive)
    #expect(session.handle(.updateRestored(.shown)) == .install)
    #expect(session.requestQuit(system: false, trusted: false) == .finish)
    _ = session.exit.finish(hidden: nil, mayHaveRecords: true)
    #expect(session.handle(.updateCancelled) == .none)
    #expect(session.handle(.trust(true)) == .none)
    _ = session.exit.confirm(quitAnyway: false)
    #expect(session.handle(.trust(true)) == .start)
    #expect(session.handle(.trust(true)) == .none)
  }

  @Test(arguments: [false, true], [false, true])
  func updateDuringMenuRestore(lostAccess: Bool, cycleEnded: Bool) {
    var session = ManagementLifecycle()
    #expect(session.handle(.trust(true)) == .start)
    #expect(session.requestQuit(system: false, trusted: true) == .restore)
    #expect(session.handle(.updateRequested) == .none)
    #expect(session.handle(.trust(!lostAccess)) == .none)

    var system = session
    #expect(system.requestQuit(system: true, trusted: !lostAccess) == .wait)
    #expect(system.exit.finish(hidden: nil, mayHaveRecords: true) == .reply)
    #expect(system.handle(.trust(true)) == .none)
    #expect(system.handle(.updateCancelled) == .none)

    guard case .confirm = session.exit.finish(hidden: nil, mayHaveRecords: true) else {
      Issue.record("Expected a quit confirmation")
      return
    }
    var quitting = session
    _ = quitting.exit.confirm(quitAnyway: true)
    #expect(quitting.handle(.trust(true)) == .none)
    #expect(quitting.handle(.updateCancelled) == .none)
    #expect(quitting.handle(.trust(true)) == .none)

    if cycleEnded { #expect(session.handle(.updateCancelled) == .none) }
    _ = session.exit.confirm(quitAnyway: false)
    let refresh = session.handle(.trust(!lostAccess))
    if cycleEnded {
      #expect(refresh == (lostAccess ? .stop : .start))
      #expect(session.update.phase == .idle)
    } else if lostAccess {
      #expect(refresh == .stopAndCheckRecords)
      #expect(session.handle(.updateRestored(.noAccess)) == .none)
    } else {
      #expect(refresh == .restoreActive)
      #expect(session.handle(.updateRestored(.hidden(["Editor"]))) == .start)
    }
    #expect(session.handle(.trust(!lostAccess)) == .none)
    if lostAccess { #expect(session.handle(.trust(true)) == .start) }
    #expect(session.handle(.trust(true)) == .none)
    #expect((session.update.deferral != nil) == !cycleEnded)
    if !cycleEnded {
      #expect(session.handle(.updateRequested) == .restoreActive)
      #expect(session.handle(.updateRestored(.shown)) == .install)
    }
  }

  @Test(arguments: [false, true])
  func updateRestoredDuringQuitConfirmation(cycleEnded: Bool) {
    var session = ManagementLifecycle()
    #expect(session.handle(.trust(true)) == .start)
    #expect(session.handle(.updateRequested) == .restoreActive)
    #expect(session.requestQuit(system: false, trusted: false) == .finish)
    _ = session.exit.finish(hidden: nil, mayHaveRecords: true)
    #expect(session.handle(.updateRestored(.shown)) == .none)
    if cycleEnded { #expect(session.handle(.updateCancelled) == .none) }
    #expect(session.handle(.trust(false)) == .none)
    _ = session.exit.confirm(quitAnyway: false)
    let refresh = session.handle(.trust(true))
    #expect(refresh == (cycleEnded ? .start : .restoreActive))
    #expect(session.handle(.trust(true)) == .none)
    if !cycleEnded { #expect(session.handle(.updateRestored(.shown)) == .install) }
  }

  @Test func quitRequests() {
    for row in Row.all {
      for stage in Row.Stage.allCases {
        for exit in exits {
          for trusted in [false, true] {
            var menu = row.session(stage, exit)
            var system = menu
            let menuAction = menu.requestQuit(system: false, trusted: trusted)
            let systemAction = system.requestQuit(system: true, trusted: trusted)
            switch exit {
            case .idle:
              #expect(menuAction == (trusted ? .restore : .finish))
              #expect(menu.exit == (trusted ? .menuRestore : .idle))
              #expect(systemAction == (trusted ? .restore : .now))
              #expect(system.exit == (trusted ? .systemRestore : .ready))
            case .menuRestore, .systemRestore:
              #expect(menuAction == .wait && menu.exit == exit)
              #expect(systemAction == .wait && system.exit == .systemRestore)
            case .ready:
              #expect(menuAction == .wait && menu.exit == .ready)
              #expect(systemAction == .now && system.exit == .ready)
            }
            #expect(system.handle(.updateCancelled, holdReason: row.hold) == .none)
          }
        }
      }
    }
  }
}
