import AppKit
import BallastCore
import SwiftUI

@main
struct BallastApp: App {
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
    MenuBarExtra("Ballast", systemImage: "square.split.2x1") {
      Text("Ballast is not managing windows yet.")
      Divider()
      Button("Quit Ballast") { NSApplication.shared.terminate(nil) }
        .keyboardShortcut("q")
    }
  }
}
