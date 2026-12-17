import BallastCore
import Testing

/// Stands in for SMAppService so no test registers a real login item.
private final class FakeLoginItems: LoginItemService {
  struct Refused: Error {}
  var status: LoginItemStatus
  /// What `register` leaves behind, as macOS decides.
  var registers: LoginItemStatus = .enabled
  var fails = false
  private(set) var calls: [String] = []

  init(_ status: LoginItemStatus = .notRegistered) { self.status = status }

  func register() throws {
    calls.append("register")
    if fails { throw Refused() }
    status = registers
  }

  func unregister() throws {
    calls.append("unregister")
    if fails { throw Refused() }
    status = .notRegistered
  }
}

@Suite struct LaunchAtLoginTests {
  @Test func startsOffWithoutRegistering() {
    let items = FakeLoginItems()
    let login = LaunchAtLogin(service: items)
    #expect(!login.isOn)
    #expect(login.status == .notRegistered)
    #expect(items.calls.isEmpty)
  }

  @Test func reflectsAnExistingRegistrationWithoutChangingIt() {
    let items = FakeLoginItems(.enabled)
    let login = LaunchAtLogin(service: items)
    #expect(login.isOn)
    #expect(items.calls.isEmpty)
  }

  @Test func turnsOnAndOff() {
    let items = FakeLoginItems()
    var login = LaunchAtLogin(service: items)
    login.set(true)
    #expect(login.status == .enabled)
    #expect(login.isOn)
    login.set(false)
    #expect(login.status == .notRegistered)
    #expect(!login.isOn)
    #expect(items.calls == ["register", "unregister"])
    #expect(login.error == nil)
  }

  @Test func showsPendingApprovalAndCanStillTurnOff() {
    let items = FakeLoginItems()
    items.registers = .requiresApproval
    var login = LaunchAtLogin(service: items)
    login.set(true)
    #expect(login.status == .requiresApproval)
    #expect(login.isOn)
    login.set(false)
    #expect(login.status == .notRegistered)
  }

  @Test func refreshPicksUpChangesMadeInSystemSettings() {
    let items = FakeLoginItems()
    var login = LaunchAtLogin(service: items)
    login.set(true)
    items.status = .requiresApproval
    login.refresh()
    #expect(login.status == .requiresApproval)
    items.status = .notRegistered
    login.refresh()
    #expect(!login.isOn)
    items.status = .enabled
    login.refresh()
    #expect(login.isOn)
  }

  @Test func failedRegistrationReportsAndKeepsTheRealStatus() {
    let items = FakeLoginItems(.notFound)
    items.fails = true
    var login = LaunchAtLogin(service: items)
    login.set(true)
    #expect(!login.isOn)
    #expect(login.status == .notFound)
    #expect(login.error?.hasPrefix("Couldn’t turn on Launch at Login") == true)
    items.fails = false
    items.status = .notRegistered
    login.set(true)
    #expect(login.error == nil)
    #expect(login.isOn)
  }

  @Test func failedUnregisterStaysOn() {
    let items = FakeLoginItems(.enabled)
    items.fails = true
    var login = LaunchAtLogin(service: items)
    login.set(false)
    #expect(login.isOn)
    #expect(login.error?.hasPrefix("Couldn’t turn off Launch at Login") == true)
  }

  @Test(arguments: [LoginItemStatus.enabled, .requiresApproval])
  func refreshClearsAFailureOnceTheStatusChanges(_ approved: LoginItemStatus) {
    let items = FakeLoginItems()
    items.fails = true
    var login = LaunchAtLogin(service: items)
    login.set(true)
    #expect(login.error != nil)
    items.status = approved
    login.refresh()
    #expect(login.isOn)
    #expect(login.error == nil)
  }

  @Test func refreshKeepsAFailureWhileTheStatusIsTheSame() {
    let items = FakeLoginItems()
    items.fails = true
    var login = LaunchAtLogin(service: items)
    login.set(true)
    login.refresh()
    #expect(login.error?.hasPrefix("Couldn’t turn on Launch at Login") == true)
    items.status = .enabled
    login.refresh()
    #expect(login.error == nil)
  }
}
