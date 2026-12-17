import BallastCore
import BallastUpdates
import ServiceManagement
import SwiftUI

/// The real login item: Ballast.app itself, through ServiceManagement.
struct MainAppLoginItem: LoginItemService {
  var status: LoginItemStatus {
    switch SMAppService.mainApp.status {
    case .enabled: .enabled
    case .requiresApproval: .requiresApproval
    case .notFound: .notFound
    default: .notRegistered
    }
  }

  func register() throws { try SMAppService.mainApp.register() }
  func unregister() throws { try SMAppService.mainApp.unregister() }
}

struct GeneralSettings: View {
  let controller: Controller
  @AppStorage("showLayoutInMenuBar") private var showLayoutInMenuBar = false

  var body: some View {
    let login = controller.launchAtLogin
    Form {
      Section {
        Toggle(
          "Launch at Login",
          isOn: Binding(get: { login.isOn }, set: { controller.setLaunchAtLogin($0) }))
        if login.status == .requiresApproval {
          Label(
            "macOS needs your approval. Allow Ballast in Login Items.",
            systemImage: "exclamationmark.triangle"
          )
          .foregroundStyle(.secondary)
          Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
        }
        if let error = login.error {
          Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        }
      } header: {
        Text("Startup")
      } footer: {
        Text("Off by default. You can also change this in System Settings → General → Login Items.")
      }
      SessionRestorationSettings(preferences: controller.sessionPreferences)
      Section("Menu Bar") {
        Toggle("Show the active Space’s layout next to the icon", isOn: $showLayoutInMenuBar)
      }
      Section {
        let updates = controller.updates
        Toggle(
          "Check for Updates Automatically",
          isOn: Binding(
            get: { updates.automaticallyChecks }, set: { updates.setAutomaticallyChecks($0) }))
        HStack {
          if let message = updates.status.message {
            Label(message, systemImage: updates.status.symbol).foregroundStyle(.secondary)
          }
          Spacer()
          Button("Check Now") { updates.check() }.disabled(!updates.canCheck)
        }
      } header: {
        Text("Updates")
      } footer: {
        Text(
          "Off by default. When on, Ballast asks GitHub once a day whether a newer signed release exists. A new version waits in the menu until you choose to install it; nothing installs without you. Before Ballast relaunches, it brings back every window it hid. Check for Updates… in the menu works whether this is on or off."
        )
      }
      Section("Configuration") {
        HStack {
          Button("Open Config File") { controller.openConfigFile() }
          Button("Reload Config") { controller.reload() }
        }
      }
    }
    .onAppear { controller.refreshLaunchAtLogin() }
    // A Settings scene gets no reliable scenePhase change on return from System Settings.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in controller.refreshLaunchAtLogin() }
  }
}

struct SessionRestorationSettings: View {
  let preferences: SessionPreferences
  @State private var confirmingClear = false

  var body: some View {
    Section {
      Toggle(
        "Session Restoration",
        isOn: Binding(get: { preferences.enabled }, set: preferences.setEnabled))
      Button("Clear Saved Session", role: .destructive) { confirmingClear = true }
        .confirmationDialog("Clear the saved session?", isPresented: $confirmingClear) {
          Button("Clear Saved Session", role: .destructive) { preferences.clear() }
        } message: {
          Text(
            "Windows that have not reopened yet lose their saved Space, order and Stack Group. "
              + "This can’t be undone.")
        }
        .accessibilityHint(
          "Deletes the saved session without changing this setting or moving windows.")
      if let error = preferences.error {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
      } else if preferences.cleared {
        Label("Previous session cleared.", systemImage: "checkmark").foregroundStyle(.secondary)
      }
    } header: {
      Text("Returning Windows")
    } footer: {
      Text(
        "You or macOS reopen apps. Ballast arranges only windows it can uniquely identify. "
          + "It saves one encrypted session on this Mac: document and app fingerprints, last seen "
          + "dates, Spaces, order, floating state, nicknames, Stack Groups and anchor percentages. "
          + "Missing windows expire after seven days. Clearing keeps this setting. Turning it off "
          + "also deletes the session and stops saving."
      )
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}
