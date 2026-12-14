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
      case .running:
        Menu("Windows") {
          ForEach(controller.windows) { window in
            Text("\(window.app) #\(window.id.number)\(window.listed ? "" : " (not listed)")")
          }
        }
      }
      Divider()
      Button("Quit Ballast") { NSApplication.shared.terminate(nil) }
        .keyboardShortcut("q")
    }
  }
}

/// Main-thread owner of the permission gate. Polls trust without ever prompting; the system
/// prompt appears only when the user chooses Grant.
@MainActor @Observable
final class Controller {
  private(set) var gate = AccessGate()
  private(set) var windows: [WindowSummary] = []
  @ObservationIgnored private var observer: WindowObserver?
  @ObservationIgnored private var workspaceTokens: [NSObjectProtocol] = []

  init() {
    refreshTrust()
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshTrust() }
    }
  }

  var status: String {
    switch gate.state {
    case .needsPermission: "Accessibility permission needed"
    case .ready: "Ready to observe windows"
    case .running: "Observing \(windows.count) windows"
    case .suspended: "Suspended: Accessibility was revoked"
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
      ?? WindowObserver { summaries in
        DispatchQueue.main.async {
          if self.windows != summaries { self.windows = summaries }
        }
      }
    self.observer = observer
    watchWorkspace(observer)
    observer.start(apps: NSWorkspace.shared.runningApplications.compactMap(Self.observed))
  }

  private func refreshTrust() {
    let wasObserving = gate.isObserving
    gate.update(trusted: AXIsProcessTrusted())
    if wasObserving && !gate.isObserving { stopObserving() }
  }

  private func stopObserving() {
    for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    workspaceTokens = []
    observer?.stop()
  }

  private func watchWorkspace(_ observer: WindowObserver) {
    let center = NSWorkspace.shared.notificationCenter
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
