import AppKit
import BallastCore
import SwiftUI
import UniformTypeIdentifiers

extension TilingMode {
  func diagnosticSession(_ state: ObserverState) -> DiagnosticSnapshot.Session {
    switch self {
    case .active: .active(spaces: state.spaces, windows: state.windows, trouble: state.trouble)
    case .restoring: .restoring
    case .paused(let kept): .paused(notRestored: kept.count)
    }
  }
}

extension Controller {
  /// The report's inputs. Free-text errors are reduced to the closed `DiagnosticIssue` set here.
  func diagnosticSnapshot() -> DiagnosticSnapshot {
    var issues: [DiagnosticIssue] = []
    if settingsStatus.holdReason != nil { issues.append(.managementHeld) }
    if settingsStatus.configError != nil { issues.append(.configurationRejected) }
    if heldEdit != nil { issues.append(.editHeld) }
    if stranded != nil { issues.append(.spacesStranded) }
    if !shortcutConflicts.isEmpty { issues.append(.shortcutConflicts) }
    #if arch(arm64)
      let architecture = "arm64"
    #elseif arch(x86_64)
      let architecture = "x86_64"
    #else
      let architecture = "other"
    #endif
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
    let build = info?["CFBundleVersion"] as? String ?? ""
    let os = ProcessInfo.processInfo.operatingSystemVersion
    return DiagnosticSnapshot(
      appVersion: build.isEmpty ? version : "\(version) (\(build))",
      systemVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
      architecture: architecture, accessibility: gate.state, displays: ActiveDisplays.snapshot(),
      configuration: config, session: tiling.diagnosticSession(state), issues: issues)
  }
}

/// Shows the diagnostic report and offers to save it. Nothing is written until the user picks
/// a destination, and what is written is the text shown.
@MainActor
final class DiagnosticWindow: NSObject, NSWindowDelegate {
  private unowned let controller: Controller
  private var window: NSWindow?

  init(controller: Controller) { self.controller = controller }

  func show() {
    let text = DiagnosticReport.text(for: controller.diagnosticSnapshot())
    let hosting = NSHostingController(
      rootView: DiagnosticView(text: text, close: { [weak self] in self?.window?.close() }))
    if let window {
      window.contentViewController = hosting
    } else {
      let window = NSWindow(contentViewController: hosting)
      window.title = "Diagnostic Report"
      window.styleMask = [.titled, .closable]
      window.isReleasedWhenClosed = false
      window.center()
      self.window = window
    }
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
  }
}

private struct DiagnosticView: View {
  let text: String
  let close: () -> Void
  @State private var failure: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        "This is everything the report contains. Ballast sends nothing anywhere; saving "
          + "writes this text to the file you choose."
      )
      .foregroundStyle(.secondary)
      ScrollView {
        Text(text)
          .font(.system(.body, design: .monospaced))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(8)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
      if let failure {
        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Close", role: .cancel, action: close).keyboardShortcut(.cancelAction)
        Button("Save…", action: save).keyboardShortcut(.defaultAction)
      }
    }
    .padding()
    .frame(width: 520, height: 460)
  }

  private func save() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Ballast Diagnostics.txt"
    panel.allowedContentTypes = [.plainText]
    let url = panel.runModal() == .OK ? panel.url : nil
    switch DiagnosticReport.save(text, to: url) {
    case .saved: close()
    case .cancelled: failure = nil
    case .failed(let message): failure = message
    }
  }
}
