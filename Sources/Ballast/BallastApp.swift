import AppKit
import ApplicationServices
import BallastCore
import SwiftUI

@main
struct BallastApp: App {
  @NSApplicationDelegateAdaptor(BallastDelegate.self) private var delegate
  private var controller: Controller { delegate.controller }

  init() {
    let running = NSRunningApplication.runningApplications(
      withBundleIdentifier: AppIdentity.bundleIdentifier
    )
    .sorted { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
    let decision = LaunchPolicy.decide(
      ownPID: ProcessInfo.processInfo.processIdentifier,
      runningPIDs: running.map(\.processIdentifier)
    )
    if case .yield(let pid) = decision {
      NSRunningApplication(processIdentifier: pid)?.activate()
      exit(0)
    }
  }

  var body: some Scene {
    MenuBarExtra(
      "Ballast",
      systemImage: controller.heldEdit == nil ? "square.split.2x1" : "exclamationmark.triangle"
    ) {
      if controller.heldEdit != nil {
        Text("config.json changed before your change was saved")
        Button("Keep My Change") { controller.resolveHeldEdit(keep: true) }
        Button("Reload File") { controller.resolveHeldEdit(keep: false) }
        Divider()
      }
      Text(controller.status)
      if let holdReason = controller.holdReason {
        Text(holdReason)
        if controller.gate.isObserving {
          Button("Restore Hidden Windows") { controller.restoreHidden() }
          if let report = controller.report { Text(report) }
        } else if let action = controller.gate.guidance.action {
          Button(action) { controller.grant() }
        }
      } else {
        switch controller.gate.state {
        case .needsPermission, .suspended:
          if controller.gate.state == .suspended {
            Text("Turn Accessibility back on to resume; windows return to their Spaces.")
          }
          if let action = controller.gate.guidance.action {
            Button(action) { controller.grant() }
          }
        case .running:
          Button("Tile Windows") { controller.perform(.tile) }
          Button("Show All Windows") { controller.perform(.showAll) }
          if let report = controller.report { Text(report) }
          Menu("Spaces") {
            let entries = SpaceBar.entries(
              spaces: controller.state.spaces, windows: controller.state.windows)
            ForEach(entries) { entry in
              SpaceMenu(entry: entry, controller: controller)
            }
            Divider()
            Button("Previous Space") { controller.perform(.showSpaceBefore) }
            Button("Next Space") { controller.perform(.showSpaceAfter) }
            Button("Last Used Space") { controller.perform(.showPreviousSpace) }
            ForEach(Heading.allCases, id: \.self) { heading in
              Button("Display \(heading.title)") { controller.perform(.focusDisplay(heading)) }
            }
          }
          if let space = controller.state.spaces.first(where: \.focused) {
            Menu("Layout") {
              ForEach(LayoutName.all, id: \.self) { layout in
                Button("\(space.layout == layout ? "✓ " : "")\(layout.title)") {
                  controller.perform(.setLayout(layout, for: space.id))
                }
              }
              Divider()
              Button("Cycle Layout") { controller.perform(.cycleLayout) }
              Button("Toggle Monocle") { controller.perform(.toggleMonocle) }
              if controller.unsavedLayout(of: space.id) != nil {
                Divider()
                Button("Save to This Setup") { controller.perform(.saveLayout(space.id)) }
              }
            }
          }
          Menu("Focused Window") {
            ForEach(Heading.allCases, id: \.self) { heading in
              Button("Focus \(heading.title)") { controller.perform(.focus(heading)) }
            }
            Button("Focus Next") { controller.perform(.focusNext) }
            Button("Focus Previous") { controller.perform(.focusPrevious) }
            Divider()
            ForEach(Heading.allCases, id: \.self) { heading in
              Button("Swap \(heading.title)") { controller.perform(.swap(heading)) }
            }
            Divider()
            let step = WindowActions.resizeStep
            Button("Wider") { controller.perform(.resize(.columns, by: step)) }
            Button("Narrower") { controller.perform(.resize(.columns, by: -step)) }
            Button("Taller") { controller.perform(.resize(.rows, by: step)) }
            Button("Shorter") { controller.perform(.resize(.rows, by: -step)) }
            Button("Float or Tile") { controller.perform(.toggleFloat) }
            Button("Maximize or Restore") { controller.perform(.toggleMaximize) }
            Divider()
            ForEach(Heading.allCases, id: \.self) { heading in
              Button("Send to Display \(heading.title)") {
                controller.perform(.sendToDisplay(heading, follow: false))
              }
            }
            ForEach(Heading.allCases, id: \.self) { heading in
              Button("Send and Follow to Display \(heading.title)") {
                controller.perform(.sendToDisplay(heading, follow: true))
              }
            }
          }
          Menu("Track") {
            Button("Group with Previous Track") { controller.perform(.groupTrack(.previous)) }
            Button("Group with Next Track") { controller.perform(.groupTrack(.next)) }
            Button("Split Out of Track") { controller.perform(.splitTrack) }
            Button("Rotate Tracks") { controller.perform(.rotateTracks) }
          }
          Menu("Space Windows") {
            let windows = controller.state.windows.filter {
              $0.space == controller.state.spaces.first(where: \.focused)?.id
            }
            let labels = AppBar.labels(windows.map { ($0.app, $0.title) })
            ForEach(Array(windows.enumerated()), id: \.element.id) { i, window in
              Button("\(window.active ? "✓ " : "")\(labels[i])") {
                controller.perform(.focusWindow(window.id))
              }
            }
            if let i = windows.firstIndex(where: \.active) {
              Divider()
              Button("Move Earlier") { controller.perform(.reorder(windows[i].id, to: i - 1)) }
              Button("Move Later") { controller.perform(.reorder(windows[i].id, to: i + 1)) }
            }
          }
          Menu("Send Focused Window To") {
            ForEach(controller.state.spaces) { space in
              Button(space.name) { controller.perform(.send(to: space.id, follow: false)) }
            }
          }
          Menu("Send and Follow") {
            ForEach(controller.state.spaces) { space in
              Button(space.name) { controller.perform(.send(to: space.id, follow: true)) }
            }
          }
          Menu("Windows") {
            ForEach(controller.state.windows) { window in
              Text(
                "\(window.app) #\(window.id.number)\(window.listed ? "" : " (not listed)")"
                  + (window.concealed ? " (hidden)" : ""))
            }
          }
        }
      }
      Divider()
      Button("Welcome Guide…") { controller.showWelcome() }
      Button("Interactive Tutorial…") { controller.showTutorial() }
      SettingsButton()
      Button("Open Config File") { controller.openConfigFile() }
      Button("Reload Config") { controller.reload() }
      if let error = controller.configError { Text(error) }
      ForEach(controller.shortcutConflicts, id: \.action) { conflict in
        Text("\(controller.title(of: conflict.action)): \(conflict.detail)")
      }
      Divider()
      Button("Quit Ballast") { NSApp.terminate(nil) }
        .keyboardShortcut("q")
    }
    Settings { SettingsView(controller: controller) }
  }
}

@MainActor
private final class BallastDelegate: NSObject, NSApplicationDelegate {
  lazy var controller = Controller()

  func applicationDidFinishLaunching(_ notification: Notification) {
    controller.observePermissions()
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    controller.prepareForExit()
  }
}

/// Opens the Settings window and brings it forward; a menu bar app is not active by itself.
private struct SettingsButton: View {
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    Button("Settings…") {
      NSApp.activate()
      openSettings()
    }
    .keyboardShortcut(",")
  }
}

/// Main-thread owner of the permission gate. Polls trust without ever prompting; the system
/// prompt appears only when the user chooses Grant.
@MainActor @Observable
final class Controller {
  private(set) var gate = AccessGate()
  private(set) var state = ObserverState()
  /// Move the highlight with the overlay, before AX finishes moving the real windows.
  private(set) var slidingTo: SpaceID?
  /// The last tile pass or Space switch; a failed switch says why it stayed.
  private(set) var report: String?
  @ObservationIgnored private var observer: WindowObserver?
  @ObservationIgnored private var workspaceTokens: [NSObjectProtocol] = []
  @ObservationIgnored private var screenToken: NSObjectProtocol?
  @ObservationIgnored private let bars = BarHost()
  @ObservationIgnored private let ring = FocusRing()
  @ObservationIgnored private let slides = SlideOverlay()
  @ObservationIgnored private var store = ConfigurationStore()
  /// The last configuration written or loaded; Settings edits always start from it.
  private(set) var config: Configuration
  /// Preview the tint on every display while the slider is moving.
  var barTintPreview: Int?
  var barTint: Int { barTintPreview ?? config.barTint }
  /// Why the last reload or Settings save was refused, if it was.
  private(set) var configError: String?
  /// Why Ballast manages no windows at all: an existing configuration never loaded, or the
  /// recovery state could not be read. Cleared only by a Reload Config that succeeds.
  private(set) var holdReason: String?
  /// A Settings change held back because the file changed since Ballast read it. Settings and
  /// the menu ask whether to reload the file (dropping it) or keep it (applying it on top of
  /// the file). No other save runs until that is answered.
  private(set) var heldEdit: ConfigurationStore.HeldEdit?
  /// Runs once the held edit is written, never on Reload File or a refused keep.
  @ObservationIgnored private var heldSaved: () -> Void = {}
  /// Spaces the file on disk drops that still hold windows. Removing them in Settings asks for
  /// each one's destination; nothing else accepts that file.
  private(set) var stranded: StrandedSpaces?
  private(set) var liveSetup: DisplaySetup?
  private(set) var working = WorkingLayouts()
  /// Shortcuts macOS or another app refused at the last registration, each with the old key it
  /// still has. Empty while Ballast's keys are off (recording, no permission, held, quitting);
  /// kept while the tutorial is key, since it teaches the keys that work once it resigns.
  private(set) var shortcutConflicts: [ShortcutConflict] = []
  /// The action whose key Settings is recording; Ballast's own keys are off meanwhile.
  private(set) var recording: String?
  /// The tutorial is the key window: Ballast's own keys are off so its keys drive the sample.
  @ObservationIgnored private var tutorialKeys = false
  /// Why the last recorded key was refused, if it was.
  private(set) var recordingError: String?
  @ObservationIgnored private let hotKeys = HotKeys()
  @ObservationIgnored private var recorder: Any?
  /// The held resize key's repeat chain; every press has its own lifetime.
  @ObservationIgnored private let held = HeldResize()
  /// Each Space button's frame in its bar, per screen, for window drops.
  @ObservationIgnored private var spaceBarItems: [UInt32: [SpaceID: CGRect]] = [:]
  /// Registered only when the user turns it on in Settings.
  private(set) var launchAtLogin = LaunchAtLogin(service: MainAppLoginItem())

  func setLaunchAtLogin(_ on: Bool) { launchAtLogin.set(on) }
  func refreshLaunchAtLogin() { launchAtLogin.refresh() }

  /// Made on first use, since its Accessibility page reads this controller.
  @ObservationIgnored private var welcome: WelcomeWindow?
  @ObservationIgnored private var tutorial: TutorialWindow?
  /// Decided in `init`, before the configuration loads, because loading writes the defaults.
  @ObservationIgnored private let isNewInstall: Bool

  init() {
    let existingInstall = [ConfigurationStore.defaultURL, RecoveryStore.defaultURL].contains {
      FileManager.default.fileExists(atPath: $0.path)
    }
    isNewInstall = Introduction().shouldShowOnLaunch(existingInstall: existingInstall)
    if case .hold(let why) = SessionStart.launch(&store, recovery: RecoveryStore()) {
      holdReason = why
    }
    config = store.active
    ring.configure(config)
    slides.onSpaceSlide = { [weak self] in self?.slidingTo = $0 }
    hotKeys.onPress = { [weak self] in self?.pressed($0) }
    hotKeys.onRelease = { [weak self] in self?.held.release($0) }
    held.step = { [weak self] name, done in
      guard let self, let action = ShortcutAction.named(name)?.action, let observer else {
        return done(false)
      }
      observer.run(action) { changed in DispatchQueue.main.async { done(changed) } }
    }
  }

  func showWelcome() {
    if welcome == nil { welcome = WelcomeWindow(introduction: Introduction(), controller: self) }
    welcome?.show()
  }

  func showTutorial() {
    if tutorial == nil { tutorial = TutorialWindow(controller: self) }
    tutorial?.show()
  }

  /// Turns Ballast's own keys off while the tutorial is the key window, and back on after.
  func setTutorialKeys(_ on: Bool) {
    guard tutorialKeys != on else { return }
    tutorialKeys = on
    registerShortcuts()
  }

  func observePermissions() {
    if isNewInstall { showWelcome() }
    refreshDisplays()
    refreshTrust()
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshTrust() }
    }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.refreshDisplays()
        self?.refreshBars()
      }
    }
  }

  /// Whether a running session tracks windows live, saving its own recovery state.
  private var tracksLive: Bool { observer != nil && gate.isObserving }

  func ruleWindows(for bundleID: String) async -> [RuleWindow] {
    await observer?.ruleWindows(for: bundleID) ?? []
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

  /// `saved` runs once the change is written: now, or after Keep My Change.
  private func write(
    _ change: @escaping (inout Configuration) throws -> Void, destinations: [SpaceID: SpaceID],
    saved: @escaping () -> Void = {}
  ) {
    guard holdReason == nil else {
      configError = "Not saved: Ballast is not managing windows until Reload Config succeeds."
      return
    }
    guard heldEdit == nil else {
      configError =
        "Not saved: config.json changed. Choose Keep My Change or Reload File for the "
        + "change waiting first."
      return
    }
    var next = config
    do {
      try change(&next)
      try store.save(next, moving: destinations, in: tracksLive ? nil : RecoveryStore())
    } catch let stale as ConfigurationStore.StaleFile {
      heldEdit = .init(change: change, destinations: destinations, file: stale.found)
      heldSaved = saved
      return
    } catch {
      configError = "\(error)"
      return
    }
    configError = nil
    apply(store.active, destinations: destinations)
    saved()
  }

  /// Reads the file again through the same validation as Settings. An unchanged file applies
  /// nothing; an invalid one, or one that drops a Space still holding windows (a file cannot
  /// say where they go), is refused and changes nothing. While held, a valid file that keeps
  /// every Space holding windows starts management once.
  @discardableResult
  func reload() -> Bool {
    if holdReason != nil {
      switch SessionStart.reload(&store, recovery: RecoveryStore()) {
      case .hold(let why):
        holdReason = why
        return false
      case .manage:
        holdReason = nil
        configError = nil
        apply(store.active, destinations: [:])
        if gate.isObserving { startObserving() }
        return true
      }
    }
    do {
      let file = try store.read()
      if let stranded = try RecoveryStore().load().stranded(by: file.configuration, running: config)
      {
        self.stranded = stranded
        configError = "Not reloaded: \(stranded)"
        return false
      }
      store.accept(file)
      configError = nil
      stranded = nil
      // An unchanged file retries keys another app held at the last registration.
      if file.configuration != config {
        apply(file.configuration, destinations: [:])
      } else {
        registerShortcuts()
      }
      return true
    } catch {
      configError = "Not reloaded: \(error)"
      return false
    }
  }

  /// Answers the held edit. Reload File reloads the file and drops the edit. Keep My Change
  /// applies it on top of the file it was held against, in one save; a removal resolves the
  /// Spaces that file drops. A file that changed again asks again; any refusal applies nothing.
  func resolveHeldEdit(keep: Bool) {
    guard let held = heldEdit else { return }
    let saved = heldSaved
    heldEdit = nil
    heldSaved = {}
    guard keep else {
      reload()
      return
    }
    guard holdReason == nil else {
      configError = "Not saved: Ballast is not managing windows until Reload Config succeeds."
      return
    }
    do {
      let next = try store.keep(
        held, over: config, recovery: RecoveryStore(), moveSaved: !tracksLive)
      configError = nil
      stranded = nil
      apply(next, destinations: held.destinations)
      saved()
    } catch let stale as ConfigurationStore.StaleFile {
      heldEdit = .init(change: held.change, destinations: held.destinations, file: stale.found)
      heldSaved = saved
    } catch let refused as StrandedSpaces {
      stranded = refused
      configError = "Not saved: \(refused)"
    } catch {
      configError = "Not saved: \(error)"
    }
  }

  func openConfigFile() {
    if !NSWorkspace.shared.open(store.url) {
      NSWorkspace.shared.activateFileViewerSelecting([store.url])
    }
  }

  /// `destinations` reach a running session's live windows here; with none, the save already
  /// moved them in the recovery state.
  private func apply(_ next: Configuration, destinations: [SpaceID: SpaceID]) {
    slides.setCaptureEnabled(next.windowSnapshots && gate.state == .running)
    config = next
    ring.configure(next)
    observer?.setConfiguration(next, destinations: destinations)
    registerShortcuts()
  }

  // MARK: Shortcuts

  /// Matches the registered keys to the configuration while observing and neither recording
  /// nor in the tutorial; otherwise registers none. Working keys stay until their replacements
  /// register.
  private func registerShortcuts() {
    guard gate.state == .running, holdReason == nil, recording == nil, !tutorialKeys else {
      return releaseShortcuts(keepConflicts: tutorialKeys)
    }
    let before = hotKeys.bindings
    shortcutConflicts = hotKeys.update(config.shortcuts)
    // A key that was unbound or moved never sends its release.
    for (name, combo) in before where hotKeys.bindings[name] != combo { held.release(name) }
  }

  /// Turns Ballast's keys off. Nothing is registered, so nothing new is reported as refused.
  private func releaseShortcuts(keepConflicts: Bool = false) {
    held.stop()
    hotKeys.removeAll()
    if !keepConflicts { shortcutConflicts = [] }
  }

  func shortcutConflict(for action: String) -> ShortcutConflict? {
    shortcutConflicts.first { $0.action == action }
  }

  func title(of action: String) -> String {
    ShortcutAction.all(spaces: config.spaces).first { $0.name == action }?.title ?? action
  }

  private func pressed(_ name: String) {
    guard let action = ShortcutAction.named(name)?.action else { return }
    guard case .resize = action else { return perform(action) }
    held.press(name)
  }

  /// Starts recording a key for `action` in Settings, or stops with nil. Ballast's own keys
  /// are off while recording, so pressing one records it instead of running it.
  func record(_ action: String?) {
    if let recorder { NSEvent.removeMonitor(recorder) }
    recorder = nil
    recording = action
    recordingError = nil
    if action != nil {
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
    let refusal = refusal(of: combo, for: action)
    record(nil)
    recordingError = refusal
    if refusal == nil { bind(action, to: combo) }
  }

  /// Why `combo` cannot replace `action`'s key, checked before the working key is replaced:
  /// another action has it, it would swallow typing, or macOS or another app holds it.
  /// Call while Ballast's own keys are off.
  private func refusal(of combo: KeyCombo, for action: String) -> String? {
    if let other = config.shortcuts.first(where: {
      $0.action != action && KeyCombo($0.keys) == combo
    }) {
      return "\(combo.symbols) is already used by \(title(of: other.action))."
    }
    if !combo.isGlobal { return "\(combo.symbols) needs ⌃, ⌥ or ⌘." }
    if HotKeys.isTaken(combo) { return "\(combo.symbols) is used by macOS or another app." }
    return nil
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
    guard let liveSetup, let resolved = config.resolution(for: liveSetup).spaces[space],
      working.hasUnsavedChanges(of: space, resolved: resolved)
    else { return nil }
    return working.layout(of: space, resolved: resolved)
  }

  private var focusedSpace: SpaceID? { state.spaces.first(where: \.focused)?.id }

  /// The one entry for window and Space actions, from the menu, the bars, keys and Settings.
  /// Layout actions change the temporary layouts here; the rest run on the observer.
  func perform(_ action: WindowAction) {
    switch action {
    case .setLayout(let layout, let space):
      changeLayout(of: space) { $0.set(layout, for: space, resolved: $1) }
    case .setFocusedLayout(let layout):
      if let space = focusedSpace { perform(.setLayout(layout, for: space)) }
    case .cycleLayout:
      if let space = focusedSpace { changeLayout(of: space) { $0.cycle(space, resolved: $1) } }
    case .toggleMonocle:
      if let space = focusedSpace {
        changeLayout(of: space) { $0.toggleMonocle(space, resolved: $1) }
      }
    case .saveLayout(let space): saveToThisSetup(space)
    case .saveFocusedLayout: if let space = focusedSpace { saveToThisSetup(space) }
    default: observer?.run(action)
    }
  }

  /// Changes `space`'s temporary layout until changed, a setup change or relaunch; saves
  /// nothing.
  private func changeLayout(
    of space: SpaceID, _ change: (inout WorkingLayouts, ResolvedSpace) -> Void
  ) {
    guard let liveSetup, let resolved = config.resolution(for: liveSetup).spaces[space] else {
      return
    }
    change(&working, resolved)
    observer?.setWorking(working, changed: space)
  }

  /// Save to This Setup: writes only `space`'s temporary layout into the live setup. A refused
  /// save writes nothing, keeps the temporary layout and says why.
  private func saveToThisSetup(_ space: SpaceID) {
    guard let liveSetup else { return }
    let name = config.spaces.first { $0.id == space.rawValue }?.name ?? "This Space"
    switch working.saveCheck(space, resolution: config.resolution(for: liveSetup), setup: liveSetup)
    {
    case .nothingUnsaved:
      configError = "Nothing to save: \(name) already shows its saved layout."
      return
    case .needsAssignment:
      configError =
        "Not saved: \(name) has no display in this setup yet. "
        + "Choose one in Settings › Spaces, then save again."
      return
    case .ready: break
    }
    guard
      let save = working.layoutSave(
        space, resolution: config.resolution(for: liveSetup), setup: liveSetup)
    else { return }
    write(
      { try save.apply(to: &$0) }, destinations: [:],
      saved: { [weak self] in
        guard let self else { return }
        working.committed(save)
        observer?.setWorking(working)
      })
  }

  private func refreshDisplays() {
    guard case .recognized(let placement) = SetupRecognizer.recognize(ActiveDisplays.snapshot())
    else { return }
    liveSetup = placement.setup
    working.sync(setup: placement.setup)
    observer?.setWorking(working)
  }

  var status: String {
    if holdReason != nil { return "Not managing windows" }
    return switch gate.state {
    case .needsPermission: "Accessibility permission needed"
    case .running: "Observing \(state.windows.count) windows"
    case .suspended: "Suspended: Accessibility was revoked"
    }
  }

  /// The system prompt at most once per launch; otherwise the Accessibility settings pane.
  /// Approval is picked up by the trust poll, never by a second prompt.
  func grant() {
    switch gate.grant() {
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

  /// Held with permission: puts back every window an earlier session hid, adopting nothing
  /// and keeping every Space's saved membership and order.
  func restoreHidden() {
    guard holdReason != nil, gate.isObserving else { return }
    makeObserver().restoreRecorded(screens: Self.screens()) { report in
      DispatchQueue.main.async { self.report = report }
    }
  }

  private func makeObserver() -> WindowObserver {
    if let observer { return observer }
    let observer = WindowObserver(
      slides: slides,
      onChange: { state in
        DispatchQueue.main.async {
          if self.state != state { self.state = state }
          self.slidingTo = nil
        }
      },
      onReport: { report in DispatchQueue.main.async { self.report = report } },
      onOutline: { [ring] focus, destination in ring.show(focus, destination: destination) })
    self.observer = observer
    return observer
  }

  private func startObserving() {
    guard holdReason == nil else { return }
    slides.setCaptureEnabled(config.windowSnapshots)
    let observer = makeObserver()
    watchWorkspace(observer)
    observer.setWorking(working)
    observer.setConfiguration(config)
    observer.displaysChanged(ActiveDisplays.snapshot(), screens: Self.screens())
    observer.start(apps: NSWorkspace.shared.runningApplications) { why in
      DispatchQueue.main.async { self.hold(why) }
    }
    refreshBars()
    registerShortcuts()
  }

  /// The recovery state could not be read as observation started: nothing was observed.
  private func hold(_ why: String) {
    holdReason = why
    stopWatching()
    refreshBars()
  }

  /// One bar panel per screen while observing; none otherwise.
  private func refreshBars() {
    let screens = gate.state == .running && holdReason == nil ? Self.screens() : []
    bars.update(screens, primaryHeight: NSScreen.screens.first?.frame.height ?? 0) {
      BarView(controller: self, screen: $0)
    }
    pushSpaceBar()
  }

  func spaceBarTarget(on screen: UInt32, at point: CGPoint) -> SpaceID? {
    spaceBarItems[screen]?.first { $0.value.contains(point) }?.key
  }

  /// Where a Space button is in its screen's bar (top-left origin), or nil once it is gone.
  func placeSpaceBarItem(_ space: SpaceID, on screen: UInt32, at frame: CGRect?) {
    guard spaceBarItems[screen]?[space] != frame else { return }
    spaceBarItems[screen, default: [:]][space] = frame
    pushSpaceBar()
  }

  /// Convert button frames to Accessibility coordinates using the bar strip's origin.
  private func pushSpaceBar() {
    var origins: [UInt32: CGPoint] = [:]
    for screen in Self.screens() { origins[screen.id] = screen.bar?.origin }
    observer?.setSpaceBar(
      spaceBarItems.flatMap { screen, items in
        origins[screen].map { origin in
          items.map { ($0.key, $0.value.offsetBy(dx: origin.x, dy: origin.y)) }
        } ?? []
      })
  }

  /// Shows every hidden window before exiting. Anything that would not come back keeps its
  /// recovery record for the next launch.
  func prepareForExit() -> NSApplication.TerminateReply {
    guard gate.isObserving, let observer else { return .terminateNow }
    stopWatching()
    observer.restoreAndStop {
      DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
    }
    return .terminateLater
  }

  /// Screens as Accessibility sees them. The first `NSScreen` is the primary, whose Cocoa
  /// origin is (0, 0) and whose top edge is y = 0 for Accessibility.
  private static func screens() -> [ScreenArea] {
    let screens = NSScreen.screens
    let primaryHeight = screens.first?.frame.height ?? 0
    return screens.map { screen in
      let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
      return ScreenArea(
        id: (number as? NSNumber)?.uint32Value ?? 0, frame: screen.frame,
        visible: screen.visibleFrame, primaryHeight: primaryHeight, bars: true,
        cutoutTop: screen.safeAreaInsets.top)
    }
  }

  private func refreshTrust() {
    guard gate.update(trusted: AXIsProcessTrusted()) else { return }
    if gate.isObserving {
      startObserving()
    } else {
      stopObserving()
    }
  }

  private func stopObserving() {
    stopWatching()
    observer?.stop()
    refreshBars()
  }

  /// Quit and loss of permission both release every global shortcut.
  private func stopWatching() {
    slides.setCaptureEnabled(false)
    for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    workspaceTokens = []
    if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
    screenToken = nil
    releaseShortcuts()
  }

  private func watchWorkspace(_ observer: WindowObserver) {
    screenToken = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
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
        center.addObserver(forName: name, object: nil, queue: .main) { _ in observer.willSleep() })
    }
    for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
      workspaceTokens.append(
        center.addObserver(forName: name, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated {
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
