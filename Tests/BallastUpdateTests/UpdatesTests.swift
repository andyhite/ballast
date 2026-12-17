import Foundation
import Sparkle
import Testing

@testable import BallastUpdates

/// Ballast's updater against the bundled Sparkle, disposable signed feeds on loopback and a
/// scripted user in place of Sparkle's windows. Nothing installs, relaunches or is shown.
@MainActor @Suite(.serialized)
struct UpdatesTests {
  @Test func automaticChecksStartOffAndPersist() throws {
    let fixture = try Fixture()
    let first = Updates(hostBundle: fixture.host, userDriver: ScriptedDriver())
    #expect(!first.automaticallyChecks)
    first.setAutomaticallyChecks(true)
    #expect(first.automaticallyChecks)
    let relaunched = Updates(hostBundle: fixture.host, userDriver: ScriptedDriver())
    #expect(relaunched.automaticallyChecks)
    relaunched.setAutomaticallyChecks(false)
    #expect(!Updates(hostBundle: fixture.host, userDriver: ScriptedDriver()).automaticallyChecks)
  }

  @Test func manualCheckWhileOptedOutOffersTheUpdate() async throws {
    let harness = try await Harness { try $0.signedFeed(items: [$0.item(build: $0.current + 1)]) }
    #expect(!harness.updates.automaticallyChecks)
    await harness.check()
    #expect(harness.driver.updatesShown == 1)
    #expect(harness.updates.status == .available(version: "0.\(harness.fixture.current + 1).0"))
    #expect(harness.relaunches == 0)
  }

  @Test func checkReportsUpToDate() async throws {
    let harness = try await Harness { try $0.signedFeed(items: [$0.item(build: $0.current)]) }
    await harness.check()
    #expect(harness.updates.status == .upToDate)
  }

  @Test func offlineBackgroundCheckStaysIdleButManualCheckReportsOffline() async throws {
    let harness = try await Harness { _ in URL(string: "http://127.0.0.1:9/appcast.xml")! }
    try await harness.backgroundCheck()
    #expect(harness.updates.status == .idle)
    await harness.check()
    #expect(harness.updates.status == .offline)
  }

  @Test(arguments: [false, true])
  func failedBackgroundCheckKeepsTheLastSuccessfulResult(newer: Bool) async throws {
    let harness = try await Harness { fixture in
      try fixture.signedFeed(items: [fixture.item(build: fixture.current + (newer ? 1 : 0))])
    }
    try await harness.backgroundCheck()
    let expected: UpdateStatus =
      newer ? .available(version: "0.\(harness.fixture.current + 1).0") : .upToDate
    #expect(harness.updates.status == expected)
    if newer {
      let item = try #require(harness.driver.lastUpdate)
      #expect(
        !harness.updates.standardUserDriverShouldHandleShowingScheduledUpdate(
          item, andInImmediateFocus: true))
    }

    try FileManager.default.removeItem(at: harness.file)
    try await harness.backgroundCheck()
    #expect(harness.updates.status == expected)
    await harness.check()
    guard case .failed = harness.updates.status else {
      Issue.record("expected a manual check failure, got \(harness.updates.status)")
      return
    }
  }

  @Test func manualRequestJoinsFailingBackgroundCheck() async throws {
    let harness = try await Harness { _ in URL(string: "http://127.0.0.1:9/appcast.xml")! }
    harness.updates.updater.checkForUpdatesInBackground()
    try #require(harness.updates.updater.sessionInProgress)
    harness.updates.check()
    #expect(harness.updates.status == .checking)
    try await until { harness.cyclesEnded == 1 }
    #expect(harness.updates.status == .offline)
    #expect(harness.updates.canCheck)
  }

  @Test(arguments: [Int.min, Int.max])
  func oversizedSparkleErrorReportsFailure(code: Int) {
    let error = NSError(domain: SUSparkleErrorDomain, code: code)
    #expect(UpdateStatus.ended(error: error, found: nil) == .failed(error.localizedDescription))
  }

  @Test func unsignedFeedReportsFailedVerification() async throws {
    let harness = try await Harness { try $0.feed(items: [$0.item(build: $0.current + 1)]) }
    try await harness.backgroundCheck()
    #expect(harness.updates.status == .unverified)
    let message = try #require(harness.updates.status.message)
    #expect(message.contains("github.com/andyhite/ballast/releases/latest"))
    await harness.check()
    #expect(harness.updates.status == .unverified)
    #expect(harness.driver.updatesShown == 0)
  }

  @Test func missingFeedReportsFailure() async throws {
    let harness = try await Harness { $0.root.appending(path: "absent.xml") }
    await harness.check()
    guard case .failed = harness.updates.status else {
      Issue.record("expected a failure, got \(harness.updates.status)")
      return
    }
  }

  @Test func duplicateRequestsRunOneCheck() async throws {
    let harness = try await Harness { try $0.signedFeed(items: [$0.item(build: $0.current + 1)]) }
    harness.driver.holdsChoice = true
    harness.updates.check()
    #expect(!harness.updates.canCheck)
    harness.updates.check()
    try await until { harness.driver.pending != nil }
    // The update is on screen: asking again brings it forward instead of checking again.
    harness.updates.check()
    #expect(harness.driver.focusRequests == 1)
    #expect(harness.updates.status == .available(version: "0.\(harness.fixture.current + 1).0"))
    harness.driver.pending?(.dismiss)
    try await until { harness.cyclesEnded == 1 }
    #expect(harness.driver.checksShown == 1)
    #expect(harness.driver.updatesShown == 1)
    #expect(harness.relaunches == 0)
  }

  @Test func failedDownloadNeverRelaunches() async throws {
    let harness = try await Harness { fixture in
      let feed = try fixture.signedFeed(items: [fixture.item(build: fixture.current + 1)])
      try FileManager.default.removeItem(
        at: fixture.root.appending(path: "Ballast-\(fixture.current + 1).zip"))
      return feed
    }
    harness.driver.choice = .install
    await harness.check()
    guard case .failed = harness.updates.status else {
      Issue.record("expected a failure, got \(harness.updates.status)")
      return
    }
    #expect(harness.relaunches == 0)
    #expect(harness.updates.canCheck)
  }

  @Test func cancelledDownloadNeverRelaunches() async throws {
    let harness = try await Harness { try $0.signedFeed(items: [$0.item(build: $0.current + 1)]) }
    harness.driver.choice = .install
    harness.driver.cancelsDownload = true
    await harness.check()
    #expect(harness.driver.downloadsStarted == 1)
    #expect(harness.relaunches == 0)
    #expect(harness.updates.canCheck)
    #expect(harness.updates.status == .available(version: "0.\(harness.fixture.current + 1).0"))
  }

  @Test func dismissedUpdateStaysAvailable() async throws {
    let harness = try await Harness { try $0.signedFeed(items: [$0.item(build: $0.current + 1)]) }
    await harness.check()
    #expect(harness.updates.status == .available(version: "0.\(harness.fixture.current + 1).0"))
    #expect(harness.updates.canCheck)
    #expect(harness.relaunches == 0)
  }
}

/// Polls until `condition` holds, failing after ten seconds.
@MainActor
func until(_ condition: () -> Bool) async throws {
  for _ in 0..<1000 {
    if condition() { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  Issue.record("timed out")
}

/// A started updater reading one feed from loopback, counting how its cycles end.
@MainActor
final class Harness {
  let fixture: Fixture
  let file: URL
  let driver = ScriptedDriver()
  let updates: Updates
  private let server: LoopbackServer
  private(set) var cyclesEnded = 0
  private(set) var relaunches = 0

  /// `make` writes the feed under the fixture's folder, served over loopback; any other URL is
  /// used as is.
  init(_ make: (Fixture) throws -> URL) async throws {
    fixture = try Fixture()
    file = try make(fixture)
    server = try await LoopbackServer(serving: fixture.root)
    let feed =
      file.isFileURL
      ? URL(string: "http://127.0.0.1:\(server.port)/\(file.lastPathComponent)")! : file
    updates = Updates(hostBundle: fixture.host, userDriver: driver, feed: feed)
    updates.onRelaunch = { [weak self] _ in self?.relaunches += 1 }
    updates.onCycleEnded = { [weak self] in self?.cyclesEnded += 1 }
    updates.start()
    try #require(updates.started)
  }

  deinit { server.stop() }

  func backgroundCheck() async throws {
    let before = cyclesEnded
    updates.updater.checkForUpdatesInBackground()
    try await until { cyclesEnded > before }
  }

  /// One manual check, to the end of its cycle.
  func check() async {
    let before = cyclesEnded
    updates.check()
    try? await until { cyclesEnded > before }
  }
}

/// Stands in for the user: answers every window Sparkle would show the way the test says.
@MainActor
final class ScriptedDriver: NSObject, SPUUserDriver {
  var choice: SPUUserUpdateChoice = .dismiss
  /// Keeps the update's reply in `pending` instead of answering.
  var holdsChoice = false
  var cancelsDownload = false
  private(set) var pending: ((SPUUserUpdateChoice) -> Void)?
  private(set) var checksShown = 0
  private(set) var updatesShown = 0
  private(set) var lastUpdate: SUAppcastItem?
  private(set) var focusRequests = 0
  private(set) var downloadsStarted = 0

  func show(
    _ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void
  ) {
    reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
  }
  func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { checksShown += 1 }
  func showUpdateFound(
    with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
    reply: @escaping (SPUUserUpdateChoice) -> Void
  ) {
    updatesShown += 1
    lastUpdate = appcastItem
    if holdsChoice { pending = reply } else { reply(choice) }
  }
  func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
  func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}
  func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
    acknowledgement()
  }
  func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
    acknowledgement()
  }
  func showDownloadInitiated(cancellation: @escaping () -> Void) {
    downloadsStarted += 1
    if cancelsDownload { cancellation() }
  }
  func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
  func showDownloadDidReceiveData(ofLength length: UInt64) {}
  func showDownloadDidStartExtractingUpdate() {}
  func showExtractionReceivedProgress(_ progress: Double) {}
  func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
    reply(.dismiss)
  }
  func showInstallingUpdate(
    withApplicationTerminated applicationTerminated: Bool,
    retryTerminatingApplication: @escaping () -> Void
  ) {}
  func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
    acknowledgement()
  }
  func showUpdateInFocus() { focusRequests += 1 }
  func dismissUpdateInstallation() {}
}
