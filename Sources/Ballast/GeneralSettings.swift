import BallastCore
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
  @Environment(\.scenePhase) private var scenePhase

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
    }
    .onChange(of: scenePhase, initial: true) { controller.refreshLaunchAtLogin() }
  }
}
