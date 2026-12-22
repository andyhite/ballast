/// Manual pause survives trust changes and cancelled updates, but never a relaunch.
package enum TilingMode: Equatable, Sendable {
  case active
  case restoring
  case paused([String])

  package func toggled(access: AccessGate, update: UpdateRelaunch) -> Self? {
    guard access.isObserving, self != .restoring, update.allowsManagement else { return nil }
    return self == .active ? .restoring : .active
  }
}

extension UpdateRelaunch {
  fileprivate var allowsManagement: Bool {
    switch phase {
    case .idle, .deferred: true
    case .restoring, .installing: false
    }
  }
}

/// Main-thread decisions only. The caller owns the observer, the Settings hold and Sparkle's
/// install block. A callback can arrive after permission, the hold or the exit phase changed.
package struct ManagementLifecycle {
  package var gate = AccessGate()
  package private(set) var tiling = TilingMode.active
  package private(set) var update = UpdateRelaunch()
  package var exit = ExitPhase.idle
  private var nativeFullScreen = false

  // The gate tracks live permission even during quit. A nil baseline means we stopped
  // watching and must reconcile on Cancel, even if permission hasn't changed.
  private var appliedTrust: Bool? = false
  // Sparkle keeps waiting for its install block if the user cancels a menu quit.
  private var updateWaitingForQuit = false

  package init() {}

  package enum Event {
    case trust(Bool)
    case nativeFullScreen(Bool)
    case toggle, retry
    case pauseFinished([String])
    case hold(String)
    case reloaded, restoreHidden
    case updateRequested
    case pausedForUpdate([String])
    case updateRestored(UpdateRelaunch.Restoration)
    case updateCancelled
  }

  package enum Action: Equatable {
    case none, start, stop, suspend, shortcuts
    case pause
    case resume(TilingMode)
    case retryActive, retryPaused
    case hold(String)
    case restoreRecorded
    case checkRecords, stopAndCheckRecords, restoreActive, restorePaused, install
  }

  /// A paused session keeps its model even without access. During an update the worker
  /// stops before the installer runs, so Settings must move saved windows itself.
  package var tracksLive: Bool {
    exit == .idle && update.allowsManagement && (gate.isObserving || tiling != .active)
  }

  package func canToggle(holdReason: String?) -> Bool {
    nextTiling(holdReason: holdReason) != nil
  }

  package func managing(holdReason: String?) -> Bool {
    tiling == .active && canToggle(holdReason: holdReason)
  }

  private func nextTiling(holdReason: String?) -> TilingMode? {
    guard !nativeFullScreen, exit == .idle, holdReason == nil else { return nil }
    return tiling.toggled(access: gate, update: update)
  }

  private mutating func beginUpdate(holdReason: String?) -> Action {
    guard update.requested() == .restore else { return .none }
    if !gate.isObserving {
      return tiling == .active && appliedTrust != false ? .stopAndCheckRecords : .checkRecords
    }
    guard holdReason == nil else { return .checkRecords }
    return tiling == .active ? .restoreActive : .restorePaused
  }

  package mutating func handle(_ event: Event, holdReason: String? = nil) -> Action {
    let step: UpdateRelaunch.Step
    switch event {
    case .nativeFullScreen(let active):
      guard active != nativeFullScreen else { return .none }
      let wasManaging = managing(holdReason: holdReason)
      nativeFullScreen = active
      if wasManaging { return .suspend }
      return managing(holdReason: holdReason) ? .start : .shortcuts
    case .trust(let trusted):
      _ = gate.update(trusted: trusted)
      guard exit == .idle else { return .none }
      // Cancel refreshes permission. Recheck the update before restarting observation.
      if updateWaitingForQuit {
        updateWaitingForQuit = false
        // A restore may have finished during the alert without handing off to Sparkle.
        if update.phase == .installing { update = UpdateRelaunch() }
        return beginUpdate(holdReason: holdReason)
      }
      guard update.allowsManagement, appliedTrust != trusted else { return .none }
      appliedTrust = trusted
      if tiling != .active { return .shortcuts }
      if !trusted { return .stop }
      return managing(holdReason: holdReason) ? .start : .none
    case .toggle:
      guard let next = nextTiling(holdReason: holdReason) else { return .none }
      let previous = tiling
      tiling = next
      return next == .active ? .resume(previous) : .pause
    case .retry:
      guard canToggle(holdReason: holdReason) else { return .none }
      if tiling == .active { return .retryActive }
      tiling = .restoring
      return .retryPaused
    case .pauseFinished(let kept):
      guard tiling == .restoring else { return .none }
      tiling = .paused(kept)
      return exit == .idle ? .shortcuts : .none
    case .hold(let reason):
      tiling = .active
      return .hold(reason)
    case .reloaded:
      return managing(holdReason: holdReason) ? .start : .none
    case .restoreHidden:
      return exit == .idle && holdReason != nil && gate.isObserving ? .restoreRecorded : .none
    case .updateRequested:
      guard exit == .idle else {
        if update.allowsManagement { updateWaitingForQuit = true }
        return .none
      }
      return beginUpdate(holdReason: holdReason)
    case .pausedForUpdate(let kept):
      guard case .restoring = update.phase else { return .none }
      if tiling != .active { tiling = .paused(kept) }
      step = update.restored(kept.isEmpty ? .shown : .hidden(kept))
    case .updateRestored(let result):
      step = update.restored(result)
    case .updateCancelled:
      updateWaitingForQuit = false
      step = update.cancelled()
    }

    if step == .resume { appliedTrust = exit == .idle ? gate.isObserving : nil }
    guard exit == .idle else {
      if step == .install { updateWaitingForQuit = true }
      return .none
    }
    switch step {
    case .install: return .install
    case .resume:
      if tiling != .active { return .shortcuts }
      return managing(holdReason: holdReason) ? .start : .none
    case .restore, .wait: return .none
    }
  }

  package enum QuitAction { case restore, finish, wait, now }

  /// Only a menu quit can ask for confirmation. AppKit can take over a pending menu restore.
  package mutating func requestQuit(system: Bool, trusted: Bool) -> QuitAction {
    if exit == .idle {
      if trusted {
        appliedTrust = nil
        exit = system ? .systemRestore : .menuRestore
        return .restore
      }
      if !system { return .finish }
      exit = .ready
      return .now
    }
    if system {
      if exit == .ready { return .now }
      exit = .systemRestore
    }
    return .wait
  }
}
