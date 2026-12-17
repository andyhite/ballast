import BallastCore
import CoreGraphics
import Foundation
import Testing

@testable import Ballast

private final class PauseClient: ConcealClient {
  var rect = CGRect(x: 100, y: 100, width: 500, height: 400)
  var responsive = true
  var probes = 0

  func frame(of window: WindowID) -> Result<CGRect, FrameError> {
    probes += 1
    return responsive ? .success(rect) : .failure(.unresponsive)
  }

  func setFrame(_ target: CGRect, current: CGRect, of window: WindowID) -> Result<Void, FrameError>
  {
    rect = target
    return .success(())
  }

  func isMinimized(_ window: WindowID) -> Result<Bool, FrameError> {
    probes += 1
    return responsive ? .success(false) : .failure(.unresponsive)
  }
}

@Suite struct TilingModeTests {
  @MainActor
  @Test func runningMenuShowsOneWarningForDelayedCommands() throws {
    var gate = ActionAgeGate()
    let now = ContinuousClock.now
    var warnings: [Note] = []
    func refused(_ message: String) {
      if let note = Note.status(access: .running, tiling: .active, commandNotice: message) {
        warnings.append(note)
      }
    }
    for _ in 0..<5 {
      gate.run(queuedAt: now - .milliseconds(1001), now: now, report: refused) {
        Issue.record("Ran an expired command")
      }
    }
    try #require(warnings.count == 1)
    #expect(warnings[0].text.contains("Dropped"))
    #expect(Note.status(access: .running, tiling: .active, commandNotice: nil) == nil)
  }

  @Test(arguments: [false, true])
  func diagnosticsFollowPauseRetriesAndResume(resumeAfterFailure: Bool) throws {
    let client = PauseClient()
    let home = client.rect
    let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let screens = [ScreenArea(id: 1, frame: frame, visible: frame, primaryHeight: 800)]
    let key = WindowKey(pid: 987_654, started: 5, number: 17)
    let window = key.id
    let space = SpaceModel(names: ["Private Space"]).spaceOrder[0]
    var state = ObserverState(
      windows: [
        WindowSummary(id: window, app: "Editor", title: "Taxes", space: space, concealed: true)
      ],
      spaces: [
        SpaceSummary(
          id: space, name: "Private Space", screen: 1, shown: false, focused: false, layout: .grid)
      ])
    var access = AccessGate()
    _ = access.update(trusted: true)
    var recovery = Recovery()
    var concealer = Concealer()
    if resumeAfterFailure {
      client.rect = home.offsetBy(dx: 1400, dy: 0)
      var saved = RecoveryState()
      saved.hidden = [RecoveryRecord(window: key, restore: home, parked: client.rect)]
      recovery = Recovery(saved)
    } else {
      let parked = try concealer.conceal(window, screens: screens, client: client).get()
      try #require(parked)
    }
    let label = "Editor #17 — /Users/private/Taxes pid 987654"
    func restore() -> TilingMode {
      let kept = recovery.revealForPause(
        live: { _ in true }, concealer: &concealer, appHidden: { _ in false },
        screens: screens, client: client)
      return .paused(kept.map { _ in label })
    }
    func report(_ mode: TilingMode) -> String {
      let probes = client.probes
      let text = DiagnosticReport.text(
        for: DiagnosticSnapshot(
          appVersion: "1", systemVersion: "15", architecture: "arm64", accessibility: access.state,
          displays: [], configuration: .defaults, session: mode.diagnosticSession(state),
          issues: []))
      #expect(client.probes == probes)
      for secret in ["Editor", "Taxes", "Private Space", "987654", "/Users"] {
        #expect(!text.contains(secret))
      }
      return text
    }

    #expect(report(.active).hasSuffix("Problems:\n  none\n"))
    client.responsive = false
    var paused = TilingMode.restoring
    for _ in 0..<2 {
      #expect(report(.restoring).hasSuffix("Problems:\n  Window restoration in progress\n"))
      paused = restore()
      #expect(paused == .paused([label]))
      let text = report(paused)
      #expect(text.contains("Accessibility: granted"))
      #expect(text.contains("Live state: not available (tiling paused)"))
      #expect(!text.contains("Windows: 1") && !text.contains("Space 1:"))
      #expect(text.hasSuffix("Problems:\n  Windows not restored: 1\n"))
    }

    state.trouble = TroubleState(unresponsive: [window.pid: label], unresolved: [window: label])
    let many = TilingMode.paused(Array(repeating: label, count: 120))
    #expect(report(many).hasSuffix("Problems:\n  Windows not restored: more than 99\n"))
    if resumeAfterFailure {
      let resumed = try #require(paused.toggled(access: access, update: UpdateRelaunch()))
      state = paused.stateOnResume
      let interim = report(resumed)
      #expect(interim.hasSuffix("Problems:\n  Windows awaiting a restore check: 1\n"))
      #expect(!interim.contains("Windows: 1") && !interim.contains("Space 1:"))
      #expect(!AppTrouble.notices(access: access.state, trouble: state.trouble).isEmpty)
      _ = access.update(trusted: false)
      let off = DiagnosticIssue.accessibilityOff.rawValue
      #expect(report(resumed).hasSuffix("Problems:\n  \(off)\n"))
      #expect(AppTrouble.notices(access: access.state, trouble: state.trouble).isEmpty)
      _ = access.update(trusted: true)

      for responsive in [false, true] {
        client.responsive = responsive
        _ = recovery.retry(
          live: { _ in true }, now: 1, force: true, concealer: &concealer, screens: screens,
          client: client)
        state = ObserverState(
          trouble: TroubleState(
            cooling: [], concealer: concealer, pending: recovery.pending(live: { _ in true }),
            name: { _ in label }))
        let problem = responsive ? "none" : "Windows that may still be hidden: 1"
        #expect(report(resumed).hasSuffix("Problems:\n  \(problem)\n"))
        let notices = AppTrouble.notices(access: access.state, trouble: state.trouble)
        #expect(notices.isEmpty == responsive)
      }
      return
    }
    client.responsive = true
    let recovered = restore()
    #expect(recovered == .paused([]))
    #expect(client.rect == home)
    #expect(report(recovered).hasSuffix("Problems:\n  none\n"))
    _ = access.update(trusted: false)
    #expect(report(recovered).contains(DiagnosticIssue.accessibilityOff.rawValue))
    _ = access.update(trusted: true)
    let resumed = try #require(recovered.toggled(access: access, update: UpdateRelaunch()))
    state = recovered.stateOnResume
    #expect(report(resumed).hasSuffix("Problems:\n  none\n"))
    #expect(AppTrouble.notices(access: access.state, trouble: state.trouble).isEmpty)
    state = ObserverState(
      windows: [WindowSummary(id: window, app: "Editor", space: space)],
      spaces: [
        SpaceSummary(
          id: space, name: "Private Space", screen: 1, shown: true, focused: true, layout: .grid)
      ])
    #expect(report(resumed).hasSuffix("Problems:\n  none\n"))
    state.trouble = TroubleState(unresponsive: [window.pid: label])
    let text = report(resumed)
    #expect(text.contains("Windows: 1 (floating 0, hidden 0)"))
    #expect(text.contains("Apps not responding: 1"))
    #expect(!text.contains("Windows that may still be hidden"))
    #expect(!text.contains("Windows not restored"))
  }

  @Test func pauseKeepsOnlyResumeAndNeverOverridesAccess() throws {
    var access = AccessGate()
    let update = UpdateRelaunch()
    var mode = TilingMode.active
    #expect(mode.toggled(access: access, update: update) == nil)
    #expect(access.update(trusted: true) == true)
    let toggle = Configuration.Shortcut(
      action: ShortcutAction.tilingToggle.name, keys: "ctrl+opt+j")
    var config = Configuration.defaults
    config.shortcuts.append(toggle)
    let saved = try Configuration.parse(config.encoded())
    for _ in 0..<3 {
      mode = try #require(mode.toggled(access: access, update: update))
      #expect(mode == .restoring)
      #expect(saved.shortcuts.filter { mode.enablesShortcut($0.action) }.isEmpty)
      #expect(mode.toggled(access: access, update: update) == nil)
      mode = .paused([])
      #expect(mode.status == "Tiling Paused")
      #expect(saved.shortcuts.filter { mode.enablesShortcut($0.action) } == [toggle])
      #expect(access.update(trusted: false) == true)
      #expect(access.state == .suspended)
      #expect(mode.toggled(access: access, update: update) == nil)
      #expect(access.update(trusted: true) == true)
      #expect(saved.shortcuts.filter { mode.enablesShortcut($0.action) } == [toggle])
      mode = try #require(mode.toggled(access: access, update: update))
      #expect(mode.status == nil)
      #expect(saved.shortcuts.filter { mode.enablesShortcut($0.action) } == config.shortcuts)
    }
  }

  @Test func deferredAndCancelledUpdatesAllowManualResumeOnlyAfterRestoration() {
    var access = AccessGate()
    #expect(access.update(trusted: true) == true)
    var update = UpdateRelaunch()
    let paused = TilingMode.paused(["Editor #2"])
    #expect(update.requested() == .restore)
    #expect(paused.toggled(access: access, update: update) == nil)
    #expect(update.restored(.hidden(["Editor #2"])) == .resume)
    #expect(update.deferral?.contains("Editor #2") == true)
    #expect(update.deferral?.contains("Retry Restore") == true)
    #expect(paused.toggled(access: access, update: update) == .active)
    #expect(update.requested() == .restore)
    #expect(update.restored(.shown) == .install)
    #expect(paused.toggled(access: access, update: update) == nil)
    #expect(update.cancelled() == .resume)
    #expect(paused.toggled(access: access, update: update) == .active)
  }

  @Test func settingsShowsTheHoldReasonForAHeldLaunch() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "config.json")
    let config = Configuration(
      spaces: [.init(id: 3, name: "Inbox")],
      shortcuts: [.init(action: "focus-space-3", keys: "ctrl+3")],
      appRules: [.init(bundleID: "com.apple.mail", space: 3, policy: .float)])
    try config.encoded().write(to: url)
    let recovery = RecoveryStore(url: dir.appending(path: "recovery.json"))
    var state = RecoveryState()
    state.spaces = [.init(id: 9, windows: [WindowKey(pid: 987_654, started: 5, number: 17)])]
    try recovery.save(state)

    var store = ConfigurationStore(url: url)
    var status = Controller.SettingsStatus(SessionStart.launch(&store, recovery: recovery))
    let reason = try #require(status.holdReason)
    #expect(reason.contains("id 9"))
    #expect(status.error == reason)
    let preview = try #require(store.lastValid)
    #expect(preview == config)
    let rule = try #require(preview.appRules.first)
    #expect(RuleLabels.summary(rule, in: preview).contains("Float in Inbox"))
    let allowedWhileHeld = status.allowEdit()
    #expect(!allowedWhileHeld)
    #expect(status.configError?.contains("Not saved") == true)
    #expect(status.error == reason)

    try FileManager.default.removeItem(at: recovery.url)
    status = Controller.SettingsStatus(SessionStart.launch(&store, recovery: recovery))
    #expect(status.error == nil)
    let allowedAfterRepair = status.allowEdit()
    #expect(allowedAfterRepair)
    status.configError = "Not saved"
    #expect(status.error == "Not saved")
  }
}
