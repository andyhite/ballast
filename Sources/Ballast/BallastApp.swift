import AppKit
import ApplicationServices
import BallastCore
import SwiftUI

@main
struct BallastApp: App {
  @State private var controller: Controller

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
    _controller = State(initialValue: Controller())
  }

  var body: some Scene {
    MenuBarExtra("Ballast", systemImage: "square.split.2x1") {
      Text(controller.status)
      switch controller.gate.state {
      case .needsPermission, .suspended:
        Button("Grant Accessibility…") { controller.grant() }
      case .ready:
        Button("Start") { controller.start() }
      case .paused:
        Button("Resume") { controller.start() }
        if let report = controller.report { Text(report) }
      case .running:
        Button("Tile Windows") { controller.tile() }
        Button("Show All Windows") { controller.showAll() }
        Button("Pause") { controller.pause() }
        if let report = controller.report { Text(report) }
        Menu("Spaces") {
          ForEach(controller.state.spaces) { space in
            Button("\(space.shown ? "✓ " : "")\(space.name)") { controller.show(space.id) }
          }
        }
        if let space = controller.state.spaces.first(where: \.focused) {
          Menu("Layout") {
            ForEach(LayoutName.all, id: \.self) { layout in
              Button("\(space.layout == layout ? "✓ " : "")\(layout.title)") {
                controller.setLayout(layout, for: space.id)
              }
            }
          }
        }
        Menu("Send Focused Window To") {
          ForEach(controller.state.spaces) { space in
            Button(space.name) { controller.send(to: space.id) }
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
      Divider()
      SettingsButton()
      Divider()
      Button("Quit Ballast") { controller.quit() }
        .keyboardShortcut("q")
    }
    Settings { SettingsView(controller: controller) }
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
  /// The last tile pass or Space switch; a failed switch says why it stayed.
  private(set) var report: String?
  @ObservationIgnored private var observer: WindowObserver?
  @ObservationIgnored private var workspaceTokens: [NSObjectProtocol] = []
  @ObservationIgnored private var screenToken: NSObjectProtocol?
  @ObservationIgnored private var store = ConfigurationStore()
  /// The last configuration written or loaded; Settings edits always start from it.
  private(set) var config: Configuration
  /// Why the last load or Settings save was refused, if it was.
  private(set) var configError: String?
  private(set) var liveSetup: DisplaySetup?
  private(set) var working = WorkingLayouts()

  init() {
    do { try store.load() } catch { configError = "\(error)" }
    config = store.active
    refreshTrust()
    refreshDisplays()
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshTrust() }
    }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshDisplays() }
    }
  }

  /// Validates and writes one Settings edit. A refused write (an invalid result, or a file that
  /// no longer parses) leaves both the file and `config` unchanged.
  func edit(_ change: (inout Configuration) throws -> Void) {
    var next = config
    do {
      try change(&next)
      try store.save(next)
      config = store.active
      configError = nil
      observer?.setConfiguration(config)
    } catch {
      configError = "\(error)"
    }
  }

  /// The temporary layout `space` shows on the live setup, when it differs from the saved one.
  func unsavedLayout(of space: SpaceID) -> LayoutName? {
    guard let liveSetup, let resolved = config.resolution(for: liveSetup).spaces[space],
      working.hasUnsavedChanges(of: space, resolved: resolved)
    else { return nil }
    return working.layout(of: space, resolved: resolved)
  }

  /// Save to This Setup: writes only `space`'s temporary layout into the live setup.
  func saveToThisSetup(_ space: SpaceID) {
    guard let liveSetup else { return }
    var working = working
    edit { config in
      working.save(
        space, resolution: config.resolution(for: liveSetup), setup: liveSetup, into: &config)
    }
    if configError == nil { self.working = working }
  }

  private func refreshDisplays() {
    guard case .recognized(let placement) = SetupRecognizer.recognize(ActiveDisplays.snapshot())
    else { return }
    liveSetup = placement.setup
    working.sync(setup: placement.setup)
  }

  var status: String {
    switch gate.state {
    case .needsPermission: "Accessibility permission needed"
    case .ready: "Ready to observe windows"
    case .running: "Observing \(state.windows.count) windows"
    case .suspended: "Suspended: Accessibility was revoked"
    case .paused: "Paused: hidden windows were shown"
    }
  }

  func grant() {
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    if AXIsProcessTrustedWithOptions(options) { refreshTrust() }
  }

  func start() {
    guard gate.start() else { return }
    let observer =
      observer
      ?? WindowObserver(
        onChange: { state in
          DispatchQueue.main.async {
            if self.state != state { self.state = state }
          }
        },
        onReport: { report in DispatchQueue.main.async { self.report = report } })
    self.observer = observer
    watchWorkspace(observer)
    observer.setConfiguration(config)
    observer.displaysChanged(ActiveDisplays.snapshot(), screens: Self.screens())
    observer.start(apps: NSWorkspace.shared.runningApplications.compactMap(Self.observed))
  }

  func tile() { observer?.tile() }
  func show(_ space: SpaceID) { observer?.show(space) }
  /// Shows `space` in `layout` until changed or relaunch; saves nothing.
  func setLayout(_ layout: LayoutName, for space: SpaceID) {
    observer?.setLayout(layout, for: space)
  }
  func showAll() { observer?.showAll() }

  /// Shows every hidden window and stops observing until Resume.
  func pause() {
    guard gate.pause() else { return }
    stopWatching()
    observer?.pause {}
  }

  /// Shows every hidden window before exiting. Anything that would not come back keeps its
  /// recovery record for the next launch.
  func quit() {
    guard gate.isObserving, let observer else { return NSApplication.shared.terminate(nil) }
    stopWatching()
    observer.pause { DispatchQueue.main.async { NSApplication.shared.terminate(nil) } }
  }

  func send(to space: SpaceID) {
    guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
    observer?.send(focusedWindowOf: pid, to: space)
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
        visible: screen.visibleFrame, primaryHeight: primaryHeight)
    }
  }

  private func refreshTrust() {
    let wasObserving = gate.isObserving
    gate.update(trusted: AXIsProcessTrusted())
    if wasObserving && !gate.isObserving { stopObserving() }
  }

  private func stopObserving() {
    stopWatching()
    observer?.stop()
  }

  private func stopWatching() {
    for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    workspaceTokens = []
    if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
    screenToken = nil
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
    on(NSWorkspace.didLaunchApplicationNotification) { app in
      if let info = Self.observed(app) { observer.appLaunched(info) }
    }
    on(NSWorkspace.didTerminateApplicationNotification) {
      observer.appTerminated($0.processIdentifier)
    }
    on(NSWorkspace.didActivateApplicationNotification) {
      observer.appChanged($0.processIdentifier, "activated")
    }
    on(NSWorkspace.didHideApplicationNotification) {
      observer.appChanged($0.processIdentifier, "hidden")
    }
    on(NSWorkspace.didUnhideApplicationNotification) {
      observer.appChanged($0.processIdentifier, "unhidden")
    }
  }

  /// Only regular (Dock) apps own manageable windows; launchers and agents are skipped.
  nonisolated private static func observed(_ app: NSRunningApplication) -> ObservedApp? {
    guard app.activationPolicy == .regular else { return nil }
    return ObservedApp(
      pid: app.processIdentifier, name: app.localizedName ?? "pid \(app.processIdentifier)")
  }
}
