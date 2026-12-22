import AppKit
import ApplicationServices
import BallastCore
import BallastUpdates
import Combine
import SwiftUI

@MainActor
private final class WindowMenuTarget: NSObject {
  let run: () -> Void
  init(_ run: @escaping () -> Void) { self.run = run }
  @objc func pick(_ sender: Any?) { run() }

  static func item(_ title: String, run: @escaping () -> Void) -> NSMenuItem {
    let target = WindowMenuTarget(run)
    let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
    item.target = target
    item.representedObject = target  // retains the target until the menu closes
    return item
  }
}

/// Held for the life of the process. Nil when another copy already manages windows.
private let managerLock = ManagerLock()

@main
struct BallastApp: App {
  @NSApplicationDelegateAdaptor(BallastDelegate.self) private var delegate
  @AppStorage("showLayoutInMenuBar") private var showLayoutInMenuBar = false
  private var controller: Controller { delegate.controller }

  init() {
    let decision = LaunchPolicy.decide(
      ownPID: ProcessInfo.processInfo.processIdentifier,
      running: NSRunningApplication.runningApplications(
        withBundleIdentifier: AppIdentity.bundleIdentifier
      ).map { (pid: $0.processIdentifier, launched: $0.launchDate) }
    )
    if case .yield(let pid) = decision {
      NSRunningApplication(processIdentifier: pid)?.activate()
      exit(0)
    }
    // Claimed only after the policy says run and never given up, so exactly one copy survives.
    if managerLock == nil { exit(0) }
  }

  var body: some Scene {
    MenuBarExtra {
      BallastMenu(controller: controller)
    } label: {
      if controller.tiling != .active {
        Image(systemName: "pause.circle").accessibilityLabel("Ballast, tiling paused")
      } else if let notice = controller.commandNotice {
        Image(systemName: "exclamationmark.triangle").accessibilityLabel("Ballast: \(notice)")
      } else if controller.heldEdit == nil {
        Image(nsImage: MenuBarIcon.stack).accessibilityLabel("Ballast")
      } else {
        Image(systemName: "exclamationmark.triangle").accessibilityLabel("Ballast")
      }
      if showLayoutInMenuBar, controller.managing,
        let title = controller.state.spaces.menuBarLayoutTitle
      {
        Text(verbatim: title)
      }
    }
    Settings { SettingsView(controller: controller) }
  }
}

/// The Stack layout as the Space Bar draws it: filled rounded tiles with a clear gap, one tall
/// tile left and two right. A template image, so the menu bar tints it for light, dark and selected.
private enum MenuBarIcon {
  static let stack: NSImage = {
    let size = NSSize(width: 22, height: 16)
    let image = NSImage(size: size, flipped: false) { _ in
      let gap: CGFloat = 2
      let half = (size.width - gap) / 2
      let row = (size.height - gap) / 2
      let tiles = [
        NSRect(x: 0, y: 0, width: half, height: size.height),
        NSRect(x: half + gap, y: 0, width: half, height: row),
        NSRect(x: half + gap, y: row + gap, width: half, height: row),
      ]
      NSColor.black.setFill()
      for tile in tiles { NSBezierPath(roundedRect: tile, xRadius: 2, yRadius: 2).fill() }
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Ballast"
    return image
  }()
}

@MainActor
private final class BallastDelegate: NSObject, NSApplicationDelegate {
  lazy var controller = Controller()

  func applicationDidFinishLaunching(_ notification: Notification) {
    controller.updates.start()
    controller.observePermissions()
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    controller.prepareForExit()
  }
}

extension TilingMode {
  var status: String? {
    switch self {
    case .active: nil
    case .restoring: "Pausing Tiling — Restoring Windows…"
    case .paused: "Tiling Paused"
    }
  }

  func enablesShortcut(_ action: String) -> Bool {
    switch self {
    case .active: true
    case .restoring: false
    case .paused: action == ShortcutAction.tilingToggle.name
    }
  }

  /// The first publication replaces this snapshot. Never reuse pre-pause lists or labels.
  var stateOnResume: ObserverState {
    var state = ObserverState()
    if case .paused(let kept) = self { state.trouble.restoresToCheck = kept.count }
    return state
  }
}

/// Main-thread owner of the permission gate. Polls trust without ever prompting; the system
/// prompt appears only when the user chooses Grant.
@MainActor @Observable
final class Controller {
  private var lifecycle = ManagementLifecycle()
  var gate: AccessGate { lifecycle.gate }
  var tiling: TilingMode { lifecycle.tiling }
  var update: UpdateRelaunch { lifecycle.update }
  var canToggle: Bool { lifecycle.canToggle(holdReason: settingsStatus.holdReason) }
  var managing: Bool { lifecycle.managing(holdReason: settingsStatus.holdReason) }
  private(set) var state = ObserverState()
  private(set) var immersive = ImmersiveSpaces()
  @ObservationIgnored private var hiddenGames: [WindowID: NSRunningApplication] = [:]
  /// Move the highlight with the overlay, before AX finishes moving the real windows.
  private(set) var slidingTo: SpaceID?
  /// The last tile pass or Space switch; a failed switch says why it stayed.
  private(set) var report: String?
  /// Keep a drag or delay refusal through tile passes until the next permitted command.
  private(set) var commandNotice: String?
  /// App trouble to show in the menu; empty unless Accessibility is on.
  var troubles: [String] {
    managing ? AppTrouble.notices(access: gate.state, trouble: state.trouble) : []
  }
  @ObservationIgnored private var observer: WindowObserver?
  @ObservationIgnored private var workspaceTokens: [NSObjectProtocol] = []
  @ObservationIgnored private var presentationWatch: AnyCancellable?
  @ObservationIgnored private var screenToken: NSObjectProtocol?
  @ObservationIgnored private var mouseMonitor: Any?
  @ObservationIgnored private let bars = BarHost()
  @ObservationIgnored private let ring = FocusRing()
  @ObservationIgnored private let slides = SlideOverlay()
  @ObservationIgnored private let overview = OverviewHost()
  @ObservationIgnored private let comparison = CompareHost()
  @ObservationIgnored lazy var windowPreviews = WindowPreviews(
    enabled: { [weak self] in self?.slides.captureEnabled == true },
    currentName: { [weak self] id in self?.state.windows.first { $0.id == id }?.name })
  private var store: ConfigurationStore
  /// The last configuration written or loaded; Settings edits always start from it.
  private(set) var config: Configuration
  var lastValidConfig: Configuration? { store.lastValid }
  /// Preview the tint on every display while the slider is moving.
  var barTintPreview: Int?
  var barTint: Int { barTintPreview ?? config.barTint }
  /// Preview a custom tint colour on every display while the colour panel is open.
  var barTintColorPreview: String?
  var barTintColor: String? { barTintColorPreview ?? config.barTintColor }

  struct SettingsStatus {
    var holdReason: String?
    var configError: String?

    init(_ start: SessionStart) {
      if case .hold(let why) = start { holdReason = why }
    }

    /// A refused edit must not obscure why Ballast isn't managing windows.
    var error: String? { holdReason ?? configError }

    mutating func allowEdit() -> Bool {
      guard holdReason != nil else { return true }
      configError = "Not saved: Ballast is not managing windows until Reload Config succeeds."
      return false
    }
  }

  private(set) var settingsStatus: SettingsStatus
  /// Where an upgraded older config.json was backed up, and how to restore it.
  var configNotice: String? { store.migration?.description }
  var configWarning: String? { store.warning }
  /// A Settings change held back because the file changed since Ballast read it. Settings and
  /// the menu ask whether to reload the file (dropping it) or keep it (applying it on top of
  /// the file). No other save runs until that is answered.
  private(set) var heldEdit: ConfigurationStore.HeldEdit?
  @ObservationIgnored private var heldLayout: WorkingLayouts.LayoutSave?
  @ObservationIgnored private var readingConfiguration = false
  /// Spaces the file on disk drops that still hold windows. Removing them in Settings asks for
  /// each one's destination; nothing else accepts that file.
  private(set) var stranded: StrandedSpaces?
  private(set) var liveSetup: DisplaySetup?
  /// Shortcuts macOS or another app refused at the last registration, each with the old key it
  /// still has. Empty while Ballast's keys are off (recording, no permission, held, quitting);
  /// kept while the tutorial is key, since it teaches the keys that work once it resigns.
  private(set) var shortcutConflicts: [ShortcutConflict] = []
  var shortcutNotice: String? { hotKeys.installError }
  /// The action whose key Settings is recording; Ballast's own keys are off meanwhile.
  private(set) var recording: String?
  /// The tutorial is the key window: Ballast's own keys are off so its keys drive the sample.
  @ObservationIgnored private var tutorialKeys = false
  /// Why the last recorded key was refused, if it was.
  private(set) var recordingError: String?
  @ObservationIgnored private let hotKeys = HotKeys()
  @ObservationIgnored private var recorder: Any?
  @ObservationIgnored private var recordingCancellation: AnyCancellable?
  /// The held resize key's repeat chain; every press has its own lifetime.
  @ObservationIgnored private let held = HeldResize()
  let spaceBarTargets = SpaceBarTargets()
  /// Registered only when the user turns it on in Settings.
  private(set) var launchAtLogin = LaunchAtLogin(service: MainAppLoginItem())
  let sessionPreferences = SessionPreferences()
  /// Checks only when asked, or daily once the user turns automatic checks on. An update that
  /// relaunches Ballast first shows every hidden window (`prepareForUpdate`).
  @ObservationIgnored let updates = Updates()

  func setLaunchAtLogin(_ on: Bool) { launchAtLogin.set(on) }
  func refreshLaunchAtLogin() { launchAtLogin.refresh() }

  /// Made on first use, since its Accessibility page reads this controller.
  @ObservationIgnored private var welcome: WelcomeWindow?
  @ObservationIgnored private var tutorial: TutorialWindow?
  @ObservationIgnored private var diagnostics: DiagnosticWindow?
  /// Decided in `init`, before the configuration loads, because loading writes the defaults.
  @ObservationIgnored private let isNewInstall: Bool

  init() {
    var store = ConfigurationStore()
    let existingInstall =
      store.hasFile || FileManager.default.fileExists(atPath: RecoveryStore.defaultURL.path)
    isNewInstall = Introduction().shouldShowOnLaunch(existingInstall: existingInstall)
    settingsStatus = SettingsStatus(
      SessionStart.launch(
        &store, recovery: RecoveryStore(), started: WindowObserver.processStart,
        alive: WindowObserver.aliveWindows()))
    config = store.active
    self.store = store
    ring.configure(config)
    slides.onSpaceSlide = { [weak self] in self?.slidingTo = $0 }
    updates.onRelaunch = { [weak self] in self?.prepareForUpdate(install: $0) }
    updates.onCycleEnded = { [weak self] in
      self?.installUpdateNow = nil
      self?.handle(.updateCancelled)
    }
    hotKeys.onPress = { [weak self] name in
      InteractionTrace.interval(.shortcut, using: InteractionTrace.live()) { self?.pressed(name) }
    }
    hotKeys.onRelease = { [weak self] in self?.held.release($0) }
  }

  func showWelcome() {
    if welcome == nil { welcome = WelcomeWindow(introduction: Introduction(), controller: self) }
    welcome?.show()
  }

  func showTutorial() {
    if tutorial == nil { tutorial = TutorialWindow(controller: self) }
    tutorial?.show()
  }

  func showDiagnostics() {
    if diagnostics == nil { diagnostics = DiagnosticWindow(controller: self) }
    diagnostics?.show()
  }

  /// Confirms, then opens the GitHub issue form; a browser that won't open gets an alert
  /// with the address to use by hand.
  func reportIssue() {
    NSApp.activate()
    let outcome = BugReport.report(
      confirm: {
        let alert = NSAlert()
        alert.messageText = "Report an Issue"
        alert.informativeText = BugReport.explanation
        alert.addButton(withTitle: "Open Issue Form")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
      },
      open: { NSWorkspace.shared.open($0) })
    if case .failed(let message) = outcome {
      let alert = NSAlert()
      alert.messageText = "Couldn't Open the Issue Form"
      alert.informativeText = message
      alert.runModal()
    }
  }

  /// Turns Ballast's own keys off while the tutorial is the key window, and back on after.
  func setTutorialKeys(_ on: Bool) {
    guard tutorialKeys != on else { return }
    tutorialKeys = on
    registerShortcuts()
  }

  func observePermissions() {
    if isNewInstall { showWelcome() }
    for name in [
      NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification,
      NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
      NSWorkspace.didTerminateApplicationNotification,
      NSWorkspace.screensDidWakeNotification,
    ] {
      NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] _ in
        MainActor.assumeIsolated { self?.refreshNativeSpace() }
      }
    }
    presentationWatch = NSApp.publisher(for: \.currentSystemPresentationOptions, options: [.new])
      .sink { [weak self] _ in self?.refreshNativeSpace() }
    // A borderless game can change modes without activating an app or changing Spaces.
    let fullScreenTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshNativeSpace() }
    }
    fullScreenTimer.tolerance = 0.1
    RunLoop.main.add(fullScreenTimer, forMode: .common)
    refreshDisplays()
    refreshTrust()
    TrustWatch.scheduleFallback { [weak self] in
      MainActor.assumeIsolated { self?.refreshTrust() }
    }
    DistributedNotificationCenter.default().addObserver(
      forName: TrustWatch.listChanged, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.refreshTrust()
        DispatchQueue.main.asyncAfter(deadline: .now() + TrustWatch.settle) {
          self?.refreshTrust()
        }
      }
    }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.refreshNativeSpace()
        self?.refreshDisplays()
        self?.refreshBars()
      }
    }
  }

  /// Whether a running session tracks windows live, saving its own recovery state.
  private var tracksLive: Bool { observer != nil && lifecycle.tracksLive }

  func ruleWindows(for bundleID: String) async -> [RuleWindow] {
    guard gate.isObserving else { return [] }
    return await observer?.ruleWindows(for: bundleID) ?? []
  }

  /// Validates and writes one Settings edit. A refused write (an invalid result, or a file that
  /// no longer parses) leaves both the file and `config` unchanged; a file edited elsewhere
  /// since it was read holds the edit until Settings or the menu gets an answer. `change` runs
  /// again on the edited file, so it must not depend on state it changes itself.
  func edit(_ change: @escaping (inout Configuration) throws -> Void) {
    write(change, destinations: [:])
  }

  /// Removes each Space in `destinations` and hands its windows to its destination.
  func removeSpaces(_ destinations: [SpaceID: SpaceID]) {
    write({ try $0.removeSpaces(destinations) }, destinations: destinations)
  }

  private func write(
    _ change: @escaping (inout Configuration) throws -> Void, destinations: [SpaceID: SpaceID],
    saving layout: WorkingLayouts.LayoutSave? = nil
  ) {
    guard settingsStatus.allowEdit() else {
      InteractionTrace.current?.finish(.refused)
      return
    }
    guard heldEdit == nil else {
      InteractionTrace.current?.finish(.refused)
      settingsStatus.configError =
        "Not saved: config.json changed. Choose Keep My Change or Reload File for the "
        + "change waiting first."
      return
    }
    var next = config
    do {
      if let stranded, !destinations.isEmpty {
        heldEdit = try stranded.holdRemoval(destinations)
        return
      }
      try change(&next)
      try store.save(next, moving: destinations, in: tracksLive ? nil : RecoveryStore())
    } catch let stale as ConfigurationStore.StaleFile {
      InteractionTrace.current?.finish(.refused)
      heldEdit = .init(change: change, destinations: destinations, file: stale.found)
      heldLayout = layout
      return
    } catch {
      InteractionTrace.current?.finish(.refused)
      settingsStatus.configError = "\(error)"
      return
    }
    settingsStatus.configError = nil
    let update = apply(store.active, destinations: destinations, saving: layout)
    observer?.setConfiguration(update)
  }

  private func changeFromFile(
    _ change: @escaping @MainActor @Sendable (Set<SpaceID>) -> WindowObserver.ConfigurationUpdate?
  ) {
    guard tracksLive, let observer else {
      if let update = change([]) { self.observer?.setConfiguration(update) }
      return
    }
    readingConfiguration = true
    observer.changeConfiguration { current, occupied in
      defer { self.readingConfiguration = false }
      guard self.settingsStatus.holdReason == nil, self.tracksLive, current == self.config else {
        self.settingsStatus.configError = "The session changed. Try again."
        return nil
      }
      return change(occupied)
    }
  }

  /// A running session refuses invalid files and stranded Spaces without changing its config.
  /// While held, show a valid file but apply it only once the session can start.
  func reload() {
    guard !readingConfiguration else { return }
    if settingsStatus.holdReason != nil {
      switch SessionStart.reload(
        &store, recovery: RecoveryStore(), started: WindowObserver.processStart,
        alive: WindowObserver.aliveWindows())
      {
      case .hold(let why):
        config = store.active
        settingsStatus.holdReason = why
        return
      case .manage:
        settingsStatus.holdReason = nil
        settingsStatus.configError = nil
        let update = apply(store.active, destinations: [:])
        observer?.setConfiguration(update)
        handle(.reloaded)
        return
      }
    }
    changeFromFile(reloadFile)
  }

  private func reloadFile(live: Set<SpaceID>) -> WindowObserver.ConfigurationUpdate? {
    do {
      let file = try store.read()
      if let stranded = try RecoveryStore().load().stranded(by: file, running: config, live: live) {
        self.stranded = stranded
        settingsStatus.configError = "Not reloaded: \(stranded)"
        return nil
      }
      try store.accept(file)
      settingsStatus.configError = nil
      stranded = nil
      // An unchanged file retries keys another app held at the last registration.
      if store.active != config { return apply(store.active, destinations: [:]) }
      registerShortcuts()
      return nil
    } catch {
      settingsStatus.configError = "Not reloaded: \(error)"
      return nil
    }
  }

  /// Answers the held edit. Reload File reloads the file and drops the edit. Keep My Change
  /// applies it on top of the file it was held against, in one save; a removal resolves the
  /// Spaces that file drops. A changed file requires fresh destination choices.
  func resolveHeldEdit(keep: Bool) {
    guard !readingConfiguration, heldEdit != nil, allowsCommand() else { return }
    guard keep else {
      heldEdit = nil
      heldLayout = nil
      reload()
      return
    }
    changeFromFile(keepEdit)
  }

  private func keepEdit(live: Set<SpaceID>) -> WindowObserver.ConfigurationUpdate? {
    guard let held = heldEdit, settingsStatus.allowEdit() else { return nil }
    let layout = heldLayout
    heldEdit = nil
    heldLayout = nil
    do {
      let next = try store.keep(
        held, over: config, recovery: RecoveryStore(), moveSaved: !tracksLive, live: live)
      settingsStatus.configError = nil
      stranded = nil
      return apply(next, destinations: held.destinations, saving: layout)
    } catch let stale as ConfigurationStore.StaleFile {
      if !held.destinations.isEmpty {
        stranded = nil
        settingsStatus.configError =
          "Not saved: config.json changed again. Reload Config and choose destinations again."
        return nil
      }
      heldEdit = .init(change: held.change, destinations: held.destinations, file: stale.found)
      heldLayout = layout
    } catch let refused as StrandedSpaces {
      stranded = refused
      settingsStatus.configError = "Not saved: \(refused)"
    } catch Configuration.AssignmentError.noDisplay {
      settingsStatus.configError =
        "Not saved: the display assignment changed. Reload Config, then use Choose display "
        + "in Settings › Spaces."
    } catch {
      settingsStatus.configError = "Not saved: \(error)"
    }
    return nil
  }

  func openConfigFile() {
    if !NSWorkspace.shared.open(store.url) {
      NSWorkspace.shared.activateFileViewerSelecting([store.url])
    }
  }

  /// `destinations` reach a running session's live windows here; with none, the save already
  /// moved them in the recovery state.
  private func apply(
    _ next: Configuration, destinations: [SpaceID: SpaceID],
    saving layout: WorkingLayouts.LayoutSave? = nil
  ) -> WindowObserver.ConfigurationUpdate {
    slides.setCaptureEnabled(next.windowSnapshots && managing)
    windowPreviews.refresh()
    let updateBars = config.barAutoHide != next.barAutoHide
    config = next
    ring.configure(next)
    if updateBars { refreshBars() }
    registerShortcuts()
    return (next, layout, destinations)
  }

  // MARK: Shortcuts

  /// Matches the registered keys to the configuration while observing and neither recording
  /// nor in the tutorial; otherwise registers none. Working keys stay until their replacements
  /// register.
  private func registerShortcuts() {
    guard canToggle, recording == nil, !tutorialKeys else {
      return releaseShortcuts(keepConflicts: tutorialKeys)
    }
    let before = hotKeys.bindings
    shortcutConflicts = hotKeys.update(config.shortcuts) { name in
      tiling.enablesShortcut(name)
        && (immersive.focused == nil || tiling != .active
          || ShortcutAction.named(name)?.action.navigatesSpaces == true)
    }
    // A key that was unbound or moved never sends its release.
    for (name, combo) in before where hotKeys.bindings[name] != combo { held.release(name) }
  }

  /// Turns Ballast's keys off. Nothing is registered, so nothing new is reported as refused.
  private func releaseShortcuts(keepConflicts: Bool = false) {
    held.stop()
    hotKeys.removeAll(keeping: config.shortcuts)
    if !keepConflicts { shortcutConflicts = [] }
  }

  func shortcutConflict(for action: String) -> ShortcutConflict? {
    shortcutConflicts.first { $0.action == action }
  }

  func title(of action: String) -> String {
    ShortcutAction.all(spaces: config.spaces).first { $0.name == action }?.title ?? action
  }

  private func pressed(_ name: String) {
    guard let action = ShortcutAction.named(name)?.action else {
      InteractionTrace.current?.finish(.dropped)
      return
    }
    guard overview.panel == nil || action == .toggleOverview || action == .toggleCompare else {
      InteractionTrace.current?.finish(.refused)
      return
    }
    if action == .toggleTiling {
      guard let observer else {
        InteractionTrace.current?.finish(.dropped)
        return
      }
      observer.requestTilingToggle { [weak self, tiling] in
        guard let self, self.tiling == tiling else {
          InteractionTrace.current?.finish(.dropped)
          return
        }
        self.perform(action)
      }
      return
    }
    guard case .resize = action else { return perform(action) }
    guard managing, let observer else {
      InteractionTrace.current?.finish(.refused)
      return
    }
    let generation = observer.actionGate.generation
    guard allowsCommand() else { return }
    var target: ResizeTarget?
    held.step = { [weak self] _, done in
      guard let observer = self?.observer else { return done(false) }
      observer.run(action, resize: target, heldSince: generation) { resized in
        target = resized
        done(resized != nil)
      }
    }
    held.press(name)
  }

  /// Starts recording a key for `action` in Settings, or stops with nil. Ballast's own keys
  /// are off while recording, so pressing one records it instead of running it.
  func record(_ action: String?) {
    if let recorder { NSEvent.removeMonitor(recorder) }
    recorder = nil
    recordingCancellation = nil
    recording = action
    recordingError = nil
    if action != nil {
      recordingCancellation = ShortcutRecording.interruptions(window: NSApp.keyWindow)
        .sink { [weak self] _ in self?.record(nil) }
      recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        MainActor.assumeIsolated { self?.recorded(event) }
        return nil
      }
    }
    registerShortcuts()
  }

  private func recorded(_ event: NSEvent) {
    guard let action = recording else { return }
    guard event.keyCode != 0x35 else { return record(nil) }  // Escape cancels.
    guard let combo = KeyCombo(event: event) else { return }
    let refusal = ShortcutRecording.refusal(
      of: combo, for: action, shortcuts: config.shortcuts, title: title(of:),
      isTaken: HotKeys.isTaken)
    record(nil)
    recordingError = refusal
    if refusal == nil { bind(action, to: combo) }
  }

  /// Sets or clears (`nil`) `action`'s key in the configuration.
  func bind(_ action: String, to combo: KeyCombo?) {
    edit { config in
      let i = config.shortcuts.firstIndex { $0.action == action }
      switch (i, combo) {
      case (let i?, let combo?): config.shortcuts[i].keys = combo.description
      case (let i?, nil): config.shortcuts.remove(at: i)
      case (nil, let combo?):
        config.shortcuts.append(.init(action: action, keys: combo.description))
      case (nil, nil): break
      }
    }
  }

  func restoreDefaultShortcuts() {
    edit { $0.shortcuts = ShortcutAction.defaults(spaces: $0.spaces) }
  }

  /// The temporary layout `space` shows on the live setup, when it differs from the saved one.
  func unsavedLayout(of space: SpaceID) -> LayoutName? {
    guard let liveSetup, state.placement?.setup == liveSetup,
      let resolved = config.resolution(for: liveSetup).spaces[space],
      state.working.hasUnsavedChanges(of: space, resolved: resolved)
    else { return nil }
    return state.working.layout(of: space, resolved: resolved)
  }

  private func displayMove(of space: SpaceID) -> DisplayMove? {
    state.moves.first { $0.setup == liveSetup && $0.roles[space] != nil }
  }

  func unsavedDisplay(of space: SpaceID) -> ScreenRole? {
    displayMove(of: space)?.roles[space]
  }

  func hasUnsavedChanges(of space: SpaceID) -> Bool {
    unsavedDisplay(of: space) != nil || unsavedLayout(of: space) != nil
  }

  private func allowsCommand() -> Bool {
    guard observer?.actionGate.allows(report: { commandNotice = $0 }) != false else { return false }
    if commandNotice != nil { commandNotice = nil }
    return true
  }

  func renameWindow(_ window: WindowSummary) {
    guard managing, allowsCommand(), let name = window.name, NSApp.modalWindow == nil else {
      InteractionTrace.current?.finish(.refused)
      return
    }
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    field.stringValue = name.nickname ?? ""
    field.placeholderString = "Nickname"
    field.setAccessibilityLabel("Window nickname")
    field.usesSingleLineMode = true
    let alert = NSAlert()
    alert.messageText = "Rename Window"
    alert.informativeText = WindowSummary.menuText(window.originalLabel)
    alert.accessoryView = field
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    NSApp.activate()
    let saved = alert.runModal() == .alertFirstButtonReturn
    observer?.rename(name, to: saved ? field.stringValue : nil)
  }

  func clearNickname(_ window: WindowSummary) {
    guard managing, allowsCommand(), let name = window.name else { return }
    observer?.rename(name, to: "")
  }

  private var focusedSpace: SpaceID? { state.spaces.first(where: \.focused)?.id }

  func resizeComparison(by delta: CGFloat, id: UUID) {
    if managing, allowsCommand() { observer?.compare(.resize(id, delta)) }
  }

  func dismissComparison(_ id: UUID) {
    if managing, allowsCommand() { observer?.compare(.dismiss(id)) }
  }

  func showGame(_ id: WindowID) {
    guard managing, allowsCommand(), let game = immersive.entries.first(where: { $0.id == id }),
      let app = NSRunningApplication(processIdentifier: id.pid), !app.isTerminated,
      hideGames(immersive.gamesToHide(on: game.screen).filter { $0.pid != id.pid })
    else { return }
    if app.isHidden, !app.unhide() {
      commandNotice = "Couldn’t show the game. Switch to it with Command-Tab."
      return
    }
    hiddenGames[id] = nil
    // Activation alone may bring up a launcher rather than the game. Keep it for games
    // without Accessibility windows and explicitly raise the selected window when available.
    app.activate()
    observer?.activateGame(id, app: app)
  }

  @discardableResult
  private func hideGames(_ games: [WindowID]) -> Bool {
    for game in games {
      guard let app = NSRunningApplication(processIdentifier: game.pid),
        !app.isTerminated, !app.isHidden
      else { continue }
      guard app.hide() else {
        commandNotice = "Couldn’t hide the game. Switch away with Command-Tab."
        return false
      }
      hiddenGames[game] = app
    }
    return true
  }

  /// The one entry for window and Space actions, from the menu, the bars, keys and Settings.
  func perform(_ action: WindowAction) {
    guard allowsCommand() else { return }
    if action == .toggleTiling { return toggleTiling() }
    guard managing else {
      InteractionTrace.current?.finish(.refused)
      return
    }
    switch immersive.route(action, spaces: state.spaces, screens: Self.screens()) {
    case .game(let id): return showGame(id)
    case .desktop(let space, let games):
      if hideGames(games) { observer?.run(.showSpace(space)) }
      return
    case .unavailable:
      InteractionTrace.current?.finish(.refused)
      return
    case .ordinary: break
    }
    switch action {
    case .preserve(let target, let axes):
      guard
        let name = target ?? WindowMenu(spaces: state.spaces, windows: state.windows)?.window.name
      else { return }
      observer?.preserve(axes, for: name, focused: target == nil)
    case .inspectAnchor:
      guard let focused = WindowMenu(spaces: state.spaces, windows: state.windows) else { return }
      let menu = Self.anchorMenu(for: focused.window, perform: perform)
      menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    case .toggleCompare:
      guard NSApp.modalWindow == nil else {
        InteractionTrace.current?.finish(.refused)
        return
      }
      observer?.compare(.toggle) { [weak self] in
        self?.held.stop()
        self?.overview.panel?.dismiss(restore: false)
      }
    case .toggleOverview:
      guard comparison.picker == nil, NSApp.modalWindow == nil else {
        InteractionTrace.current?.finish(.refused)
        return
      }
      held.stop()
      overview.toggle(
        state: state, screens: Self.screens(), previews: windowPreviews,
        focusedWindow: observer?.lastFocusedWindow
      ) { [weak self] selection in self?.observer?.select(selection) }
    case .groupWith:
      guard let focused = WindowMenu(spaces: state.spaces, windows: state.windows),
        let menu = Self.groupMenu(for: focused.window, state: state, perform: perform)
      else { return }
      menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    case .moveFocusedGroup, .ungroup(nil), .detachWindow(nil), .cycleMember(nil, _):
      guard let window = WindowMenu(spaces: state.spaces, windows: state.windows)?.window,
        window.stack != nil
      else { return }
      let availability = StackAvailability(state, in: window.space)
      switch action {
      case .cycleMember(_, let direction):
        guard availability.canCycle(window, direction) else { return }
      case .detachWindow:
        guard availability.canSeparate(window) else { return }
      default:
        guard availability.canEditStack(window) else { return }
      }
      observer?.run(action)
    case .renameFocusedWindow:
      if let menu = WindowMenu(spaces: state.spaces, windows: state.windows) {
        renameWindow(menu.window)
      }
    case .setLayout(let layout, let space):
      changeLayout(of: space) { $0.set(layout, for: space, resolved: $1) }
    case .setFocusedLayout(let layout):
      if let space = focusedSpace { perform(.setLayout(layout, for: space)) }
    case .cycleLayout:
      if let space = focusedSpace {
        let order = config.cycleOrder
        changeLayout(of: space) { $0.cycle(space, resolved: $1, among: order) }
      }
    case .toggleMonocle:
      if let space = focusedSpace {
        changeLayout(of: space) { $0.toggleMonocle(space, resolved: $1) }
      }
    case .saveLayout(let space): saveToThisSetup(space)
    case .saveFocusedLayout: if let space = focusedSpace { saveToThisSetup(space) }
    default: observer?.run(action)
    }
  }

  static func anchorMenu(for window: WindowSummary, perform: @escaping (WindowAction) -> Void)
    -> NSMenu
  {
    let menu = NSMenu(title: "Anchor")
    menu.autoenablesItems = false
    menu.addItem(.sectionHeader(title: WindowSummary.menuText(window.label)))
    for line in AnchorStatus(window)?.lines ?? ["No anchor"] {
      let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
      item.isEnabled = false
      menu.addItem(item)
    }
    menu.addItem(.separator())
    for choice in AnchorChoice.choices(for: window) {
      let item = WindowMenuTarget.item(choice.title) {
        if let action = choice.action { perform(action) }
      }
      item.state = choice.selected ? .on : .off
      item.isEnabled = choice.action != nil
      menu.addItem(item)
    }
    return menu
  }

  static func groupMenu(
    for window: WindowSummary, state: ObserverState, perform: @escaping (WindowAction) -> Void
  ) -> NSMenu? {
    let choices = state.groupTargets(for: window)
    guard !choices.isEmpty else { return nil }
    let menu = NSMenu(title: "Group With")
    menu.autoenablesItems = false
    for choice in choices {
      menu.addItem(
        WindowMenuTarget.item(WindowSummary.menuText(choice.label)) {
          perform(.groupWindow(window.id, with: choice.id))
        })
    }
    return menu
  }

  /// Changes `space`'s temporary layout until changed, a setup change or relaunch; saves
  /// nothing.
  private func changeLayout(
    of space: SpaceID, _ change: @escaping @Sendable (inout WorkingLayouts, ResolvedSpace) -> Void
  ) {
    guard let liveSetup, let resolved = config.resolution(for: liveSetup).spaces[space] else {
      return
    }
    observer?.changeLayout(of: space) { change(&$0, resolved) }
  }

  private func saveToThisSetup(_ space: SpaceID) {
    guard let liveSetup else { return }
    observer?.readLayouts { [weak self] working, moves in
      guard let self, self.managing, self.liveSetup == liveSetup else {
        InteractionTrace.current?.finish(.dropped)
        return
      }
      let move = moves.first { $0.setup == liveSetup && $0.roles[space] != nil }
      self.save(space, in: liveSetup, working: working, move: move)
    }
  }

  /// One replayable edit, even when two Spaces exchanged displays.
  private func save(
    _ space: SpaceID, in liveSetup: DisplaySetup, working: WorkingLayouts, move: DisplayMove?
  ) {
    let resolution = config.resolution(for: liveSetup)
    let layout = working.layoutSave(space, resolution: resolution, setup: liveSetup)
    if working.saveCheck(space, resolution: resolution, setup: liveSetup) == .needsAssignment
      || move?.roles.keys.contains(where: { resolution.spaces[$0]?.isFallback == true }) == true
    {
      InteractionTrace.current?.finish(.refused)
      settingsStatus.configError =
        "Not saved: choose a display for each affected Space in Settings › Spaces first."
      return
    }
    guard move != nil || layout != nil else { return }
    write(
      {
        try move?.apply(to: &$0)
        try layout?.apply(to: &$0)
      }, destinations: [:], saving: layout)
  }

  private func refreshDisplays() {
    guard case .recognized(let placement) = SetupRecognizer.recognize(ActiveDisplays.snapshot())
    else { return }
    liveSetup = placement.setup
    observer?.syncWorking(setup: placement.setup)
  }

  /// The system prompt at most once per launch; otherwise the Accessibility settings pane.
  /// Approval is picked up by the trust watch, never by a second prompt.
  func grant() {
    switch lifecycle.gate.grant() {
    case .systemPrompt:
      let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
      if AXIsProcessTrustedWithOptions(options) { refreshTrust() }
    case .systemSettings:
      let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
      NSWorkspace.shared.open(URL(string: pane)!)
    case nil:
      break
    }
  }

  private func toggleTiling() {
    refreshTrust()
    handle(.toggle)
  }

  func retryRestore() {
    guard allowsCommand() else { return }
    refreshTrust()
    handle(.retry)
  }

  func restoreHidden() { handle(.restoreHidden) }

  private func handle(_ event: ManagementLifecycle.Event) {
    let action = lifecycle.handle(event, holdReason: settingsStatus.holdReason)
    switch action {
    case .none:
      if case .toggle = event { InteractionTrace.current?.finish(.refused) }
    case .start: startObserving()
    case .suspend:
      observer?.suspendForFullScreen()
      stopWatching(keepGames: true)
      refreshBars()
    case .stop, .stopAndCheckRecords:
      stopWatching()
      observer?.stop()
      refreshBars()
      if action == .stopAndCheckRecords { handle(.updateRestored(unmanagedRestoration())) }
    case .shortcuts: registerShortcuts()
    case .pause:
      stopWatching()
      restoreForPause()
      refreshBars()
    case .resume(let previous):
      let observer = makeObserver()
      observer.setImmersiveWindows(Set(immersive.entries.map(\.id)))
      state = previous.stateOnResume
      report = nil
      slides.setCaptureEnabled(config.windowSnapshots)
      watchWorkspace(observer)
      refreshDisplays()
      observer.resume(
        apps: NSWorkspace.shared.runningApplications, displays: ActiveDisplays.snapshot(),
        screens: Self.screens())
      refreshBars()
      registerShortcuts()
    case .retryActive: observer?.retryRestore()
    case .retryPaused:
      releaseShortcuts()
      restoreForPause()
    case .hold(let reason):
      settingsStatus.holdReason = reason
      stopWatching()
      refreshBars()
    case .restoreRecorded:
      makeObserver().restoreRecorded(screens: Self.screens()) { report, _ in
        DispatchQueue.main.async { self.report = report }
      }
    case .checkRecords: handle(.updateRestored(unmanagedRestoration()))
    case .restoreActive:
      stopWatching()
      makeObserver().restoreForUpdate { kept in
        DispatchQueue.main.async { self.restoredForUpdate(kept) }
      }
      refreshBars()
    case .restorePaused:
      stopWatching()
      makeObserver().pause(screens: Self.screens(), leaving: true) { kept in
        DispatchQueue.main.async { self.handle(.pausedForUpdate(kept)) }
      }
    case .install:
      let install = installUpdateNow
      installUpdateNow = nil
      install?()
    }
  }

  private func restoreForPause() {
    makeObserver().pause(screens: Self.screens()) { kept in
      DispatchQueue.main.async { self.handle(.pauseFinished(kept)) }
    }
  }

  private func makeObserver() -> WindowObserver {
    if let observer { return observer }
    let observer = WindowObserver(
      slides: slides, sessionStore: sessionPreferences.store, spaceBar: spaceBarTargets,
      onChange: { state in
        DispatchQueue.main.async { [trace = InteractionTrace.current] in
          if self.focusedSpace != state.spaces.first(where: \.focused)?.id {
            self.immersive.desktopChanged()
          }
          if self.state != state {
            // Overview, focus changes and send-and-follow can switch Spaces on the worker.
            if self.managing, !self.immersive.entries.isEmpty {
              for space in state.spaces where space.shown {
                if let screen = space.screen,
                  self.state.spaces.contains(where: {
                    $0.screen == screen && $0.shown && $0.id != space.id
                  })
                {
                  self.hideGames(self.immersive.gamesToHide(on: screen))
                }
              }
            }
            self.bars.validateDrags(state)
            let comparing = self.state.comparison != nil || state.comparison != nil
            self.state = state
            trace?.feedback()
            self.windowPreviews.refresh()
            self.overview.panel?.picker.update(state)
            if comparing, self.managing {
              if state.comparison?.handlesEscape == true {
                self.overview.panel?.dismiss(restore: false)
              }
              self.comparison.update(
                state, primaryHeight: NSScreen.screens.first?.frame.height ?? 0,
                previews: self.windowPreviews
              ) { [weak observer = self.observer] in observer?.compare($0) }
            }
          }
          // An equal write still notifies every Space bar row.
          if self.slidingTo != nil { self.slidingTo = nil }
        }
      },
      onReport: { report in DispatchQueue.main.async { self.report = report } },
      onCommandRefusal: { reason in
        DispatchQueue.main.async { if self.canToggle { self.commandNotice = reason } }
      },
      onOutline: { [ring] focus, destination in ring.show(focus, destination: destination) },
      onRaise: { [ring] window in ring.raised(window) })
    self.observer = observer
    return observer
  }

  private func startObserving() {
    slides.setCaptureEnabled(config.windowSnapshots)
    let observer = makeObserver()
    observer.setImmersiveWindows(Set(immersive.entries.map(\.id)))
    watchWorkspace(observer)
    observer.setConfiguration((config, nil, [:]))
    if let liveSetup { observer.syncWorking(setup: liveSetup) }
    observer.displaysChanged(ActiveDisplays.snapshot(), screens: Self.screens())
    observer.start(apps: NSWorkspace.shared.runningApplications) { why in
      DispatchQueue.main.async { self.handle(.hold(why)) }
    }
    refreshBars()
    registerShortcuts()
  }

  /// One bar panel per screen while observing; none otherwise.
  private func refreshBars() {
    let screens = managing ? Self.screens().filter { immersive.covering($0.id) == nil } : []
    bars.update(screens, primaryHeight: NSScreen.screens.first?.frame.height ?? 0, controller: self)
  }

  func miniature(_ placement: BarPlacement) async -> SpaceMiniature? {
    guard managing, let observer else { return nil }
    return await observer.miniature(placement)
  }

  func quit() {
    _ = requestQuit(system: false)
  }

  func prepareForExit() -> NSApplication.TerminateReply {
    requestQuit(system: true)
  }

  private func requestQuit(system: Bool) -> NSApplication.TerminateReply {
    switch lifecycle.requestQuit(system: system, trusted: AXIsProcessTrusted()) {
    case .now: return .terminateNow
    case .wait: return .terminateLater
    case .finish: finishQuit(nil)
    case .restore: restoreForExit()
    }
    return .terminateLater
  }

  private func restoreForExit() {
    stopWatching()
    makeObserver().restoreAndStop(screens: Self.screens()) { kept in
      DispatchQueue.main.async { self.finishQuit(kept) }
    }
  }

  private func finishQuit(_ kept: [String]?) {
    var phase = lifecycle.exit
    let decision = phase.finish(hidden: kept, mayHaveRecords: unmanagedRestoration() != .shown)
    lifecycle.exit = phase
    switch decision {
    case .reply:
      NSApp.reply(toApplicationShouldTerminate: true)
      return
    case .exit: break
    case .confirm(let text):
      let alert = NSAlert()
      alert.messageText = "Quit Ballast anyway?"
      alert.informativeText = text
      alert.addButton(withTitle: "Quit Anyway")
      alert.addButton(withTitle: "Cancel")
      NSApp.activate()
      let quitAnyway = alert.runModal() == .alertFirstButtonReturn
      guard lifecycle.exit.confirm(quitAnyway: quitAnyway) else {
        refreshTrust()
        return
      }
    case .notify(let text):
      let alert = NSAlert()
      alert.messageText = "Some windows are still hidden"
      alert.informativeText = text
      alert.addButton(withTitle: "Quit Ballast")
      NSApp.activate()
      alert.runModal()
    }
    NSApp.terminate(nil)
  }

  /// Sparkle's go-ahead for that update, kept while it waits.
  @ObservationIgnored private var installUpdateNow: (() -> Void)?

  /// Sparkle is ready to replace Ballast and relaunch it; `install` lets it go ahead. Every
  /// hidden window is shown first, as on quit. When any stays hidden the update waits,
  /// management resumes with its recovery records, and the menu offers Install Update.
  func prepareForUpdate(install: @escaping () -> Void) {
    installUpdateNow = install
    handle(.updateRequested)
  }

  /// Tries the waiting update again.
  func retryUpdate() {
    if allowsCommand(), installUpdateNow != nil { handle(.updateRequested) }
  }

  private func restoredForUpdate(_ kept: [String]?) {
    let result = kept.map { $0.isEmpty ? .shown : UpdateRelaunch.Restoration.hidden($0) }
    handle(.updateRestored(result ?? unmanagedRestoration()))
  }

  private func unmanagedRestoration() -> UpdateRelaunch.Restoration {
    let recorded = try? RecoveryStore().load()
    return UpdateRelaunch.unmanaged(
      access: gate.isObserving, held: settingsStatus.holdReason, recorded: recorded,
      started: WindowObserver.processStart,
      alive: recorded?.hidden.isEmpty == false ? WindowObserver.aliveWindows() : nil)
  }

  /// Screens as Accessibility sees them. The first `NSScreen` is the primary, whose Cocoa
  /// origin is (0, 0) and whose top edge is y = 0 for Accessibility.
  static func screens() -> [ScreenArea] {
    let screens = NSScreen.screens
    let primaryHeight = screens.first?.frame.height ?? 0
    return screens.map { screen in
      let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
      return ScreenArea(
        id: (number as? NSNumber)?.uint32Value ?? 0, frame: screen.frame,
        visible: screen.visibleFrame, primaryHeight: primaryHeight, bars: true,
        cutoutTop: screen.safeAreaInsets.top, maximumFramesPerSecond: screen.maximumFramesPerSecond)
    }
  }

  private func refreshNativeSpace() {
    let known = Set(immersive.entries.map(\.id))
    guard let snapshot = WindowGeometry.fullScreenSnapshot(config: config, known: known) else {
      return
    }
    if snapshot.suspended { return handle(.nativeFullScreen(true)) }
    var next = immersive
    for (id, app) in hiddenGames where app.isTerminated || !app.isHidden {
      hiddenGames[id] = nil
    }
    next.update(snapshot, spaces: state.spaces, hidden: Set(hiddenGames.keys)) { id in
      NSRunningApplication(processIdentifier: id.pid)?.localizedName ?? "Game"
    }
    if next != immersive {
      immersive = next
      if managing {
        let windows = Set(next.entries.map(\.id))
        if windows != known { observer?.setImmersiveWindows(windows) }
        if snapshot.focused != nil {
          overview.panel?.dismiss(restore: false)
          windowPreviews.dismiss()
        }
        refreshBars()
        registerShortcuts()
      }
    }
    handle(.nativeFullScreen(false))
  }

  private func refreshTrust() {
    refreshNativeSpace()
    windowPreviews.refresh()
    let trusted = AXIsProcessTrusted()
    overview.panel?.refreshPermissions(trusted: trusted)
    handle(.trust(trusted))
  }

  /// Quit and loss of permission both release every global shortcut.
  private func stopWatching(keepGames: Bool = false) {
    if !keepGames {
      for app in hiddenGames.values where !app.isTerminated && app.isHidden { app.unhide() }
      hiddenGames.removeAll()
    }
    commandNotice = nil
    bars.cancelDrags()
    slides.setCaptureEnabled(false)
    overview.panel?.dismiss(restore: false)
    comparison.dismiss()
    windowPreviews.dismiss()
    for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    workspaceTokens = []
    if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
    screenToken = nil
    if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    mouseMonitor = nil
    observer?.setMouseDown(nil)
    releaseShortcuts()
  }

  private func watchWorkspace(_ observer: WindowObserver) {
    let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp]
    mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: buttons) { event in
      observer.setMouseDown(event.type == .leftMouseDown ? event.cgEvent?.location : nil)
    }
    screenToken = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.comparison.dismiss()
        observer.displaysChanged(ActiveDisplays.snapshot(), screens: Self.screens())
      }
    }
    let center = NSWorkspace.shared.notificationCenter
    observer.setReduceMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    workspaceTokens.append(
      center.addObserver(
        forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated {
          observer.setReduceMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
      })
    for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
      workspaceTokens.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.bars.cancelDrags()
            self?.overview.panel?.dismiss(restore: false)
            self?.comparison.dismiss()
            observer.willSleep()
          }
        })
    }
    for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
      workspaceTokens.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.overview.panel?.dismiss(restore: false)
            observer.didWake(ActiveDisplays.snapshot(), screens: Self.screens())
          }
        })
    }
    func on(_ name: Notification.Name, _ handle: @escaping @Sendable (NSRunningApplication) -> Void)
    {
      workspaceTokens.append(
        center.addObserver(forName: name, object: nil, queue: nil) { note in
          if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            handle(app)
          }
        })
    }
    on(NSWorkspace.didLaunchApplicationNotification) { observer.appLaunched($0) }
    on(NSWorkspace.didTerminateApplicationNotification) { observer.appTerminated($0) }
    on(NSWorkspace.didActivateApplicationNotification) { observer.appChanged($0, "activated") }
    on(NSWorkspace.didHideApplicationNotification) { observer.appChanged($0, "hidden") }
    on(NSWorkspace.didUnhideApplicationNotification) { observer.appChanged($0, "unhidden") }
  }
}
