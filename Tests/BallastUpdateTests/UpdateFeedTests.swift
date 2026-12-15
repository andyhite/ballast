import CryptoKit
import Foundation
import Network
import Sparkle
import Testing

/// Runs the bundled Sparkle against disposable keys, feeds and archives under Ballast's shipped
/// Info.plist settings. Only information checks run: nothing is downloaded, installed or shown,
/// and feeds come from a loopback server that lives for one check.
@MainActor @Suite(.serialized)
struct UpdateFeedTests {
  @Test func signedFeedOffersNewerBuild() async throws {
    let fixture = try Fixture()
    let feed = try fixture.signedFeed(items: [fixture.item(build: fixture.current + 1)])
    #expect(try await fixture.check(feed) == .found(build: "\(fixture.current + 1)"))
  }

  @Test func feedWithoutSignatureIsRejected() async throws {
    let fixture = try Fixture()
    let outcome = try await fixture.check(
      fixture.feed(items: [fixture.item(build: fixture.current + 1)]))
    #expect(outcome.isFeedRejection)
  }

  @Test func feedSignedWithAnotherKeyIsRejected() async throws {
    let fixture = try Fixture()
    let feed = try fixture.signedFeed(
      items: [fixture.item(build: fixture.current + 1)], key: Curve25519.Signing.PrivateKey())
    #expect(try await fixture.check(feed).isFeedRejection)
  }

  @Test func feedTamperedAfterSigningIsRejected() async throws {
    let fixture = try Fixture()
    let newer = fixture.current + 1
    let feed = try fixture.signedFeed(items: [fixture.item(build: newer)])
    let signed = try String(contentsOf: feed, encoding: .utf8)
    try signed.replacingOccurrences(of: "Ballast-\(newer).zip", with: "Ballast-evil.zip")
      .write(to: feed, atomically: true, encoding: .utf8)
    #expect(try await fixture.check(feed).isFeedRejection)
  }

  @Test func signedFeedForAnotherAppIsRejected() async throws {
    let fixture = try Fixture()
    let feed = try fixture.signedFeed(
      items: [fixture.item(build: fixture.current + 1)],
      bundleIdentifier: try #require(Fixture.shippedInfo()["CFBundleIdentifier"] as? String))
    #expect(try await fixture.check(feed).isFeedRejection)
  }

  @Test func staleFeedOffersNothing() async throws {
    let fixture = try Fixture()
    let feed = try fixture.signedFeed(items: [
      fixture.item(build: fixture.current - 1), fixture.item(build: fixture.current),
    ])
    #expect(try await fixture.check(feed) == .upToDate)
  }

  @Test(arguments: ["missing feed", "refused connection"])
  func unavailableFeedFails(_ source: String) async throws {
    let fixture = try Fixture()
    let feed =
      source == "missing feed"
      ? fixture.root.appending(path: "absent.xml")
      : URL(string: "http://127.0.0.1:9/appcast.xml")!
    guard case .failed(let code, _) = try await fixture.check(feed) else {
      Issue.record("an unavailable feed produced an update result")
      return
    }
    #expect(code != SUError.noUpdateError.rawValue)
  }

  @Test func shippedSettingsRequireSignedUpdatesWithoutUnattendedInstall() throws {
    let info = try Fixture.shippedInfo()
    for key in [
      "SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier",
    ] {
      #expect(info[key] as? Bool == true, "\(key)")
    }
    for key in [
      "SUAutomaticallyUpdate", "SUAllowsAutomaticUpdates", "SUAllowsPackageUpdates",
      "SUEnableAutomaticChecks",
    ] {
      #expect(info[key] as? Bool == false, "\(key)")
    }
    // Zero keeps a failing feed signature fatal forever instead of falling back after 20 days.
    #expect(info["SUSignedFeedFailureExpirationInterval"] as? Int == 0)
    let feed = try #require(URL(string: info["SUFeedURL"] as? String ?? ""))
    #expect(feed.scheme == "https")
  }

  @Test func updaterRefusesToStartWithoutPublicKey() throws {
    let fixture = try Fixture(omitsPublicKey: true)
    let updater = fixture.updater(delegate: nil)
    #expect(throws: (any Error).self) { try updater.start() }
  }

  @Test func updaterRefusesToStartWithInvalidPublicKey() throws {
    let fixture = try Fixture(publicKey: Data(repeating: 7, count: 16).base64EncodedString())
    let updater = fixture.updater(delegate: nil)
    #expect(throws: (any Error).self) { try updater.start() }
  }

  @Test func releaseFeedOffersTheExactSignedArtifact() async throws {
    let fixture = try Fixture()
    let build = fixture.current + 1
    let feed = try #require(try fixture.releaseFeed(version: "9.0.0", build: build))
    #expect(try await fixture.check(feed) == .found(build: "\(build)"))
    let item = try #require(fixture.found)
    let tag = "https://github.com/andyhite/ballast/releases/download/v9.0.0"
    #expect(item.fileURL?.absoluteString == "\(tag)/Ballast-9.0.0-\(build).dmg")
    #expect(item.displayVersionString == "9.0.0")
    #expect(item.minimumSystemVersion == "15.0")
    #expect(item.itemDescriptionFormat == "markdown")
    #expect(item.itemDescription?.contains("- keep <focus> & order") == true)
    let archive = try Data(contentsOf: fixture.releaseArchive(version: "9.0.0", build: build))
    #expect(item.contentLength == UInt64(archive.count))
    let enclosure = try #require(item.propertiesDictionary["enclosure"] as? [String: Any])
    let signature = try #require(
      Data(base64Encoded: enclosure["sparkle:edSignature"] as? String ?? ""))
    #expect(fixture.key.publicKey.isValidSignature(signature, for: archive))
  }

  @Test func stableReleaseAfterCandidatesReachesCandidateInstalls() async throws {
    let fixture = try Fixture(version: "9.0.0-rc.2", build: try Fixture.shippedBuild() + 1)
    let build = fixture.current + 1
    let feed = try #require(try fixture.releaseFeed(version: "9.0.0", build: build))
    #expect(try await fixture.check(feed) == .found(build: "\(build)"))
  }

  @Test func releaseCandidateNeverEntersTheFeed() throws {
    let fixture = try Fixture()
    #expect(try fixture.releaseFeed(version: "9.0.0-rc.1", build: fixture.current + 1) == nil)
  }
}

enum Outcome: Equatable {
  case found(build: String)
  case upToDate
  case failed(code: Int, description: String)

  /// Sparkle reports every unverifiable feed as a parse error and never offers its items.
  var isFeedRejection: Bool {
    if case .failed(let code, _) = self {
      code == SUError.appcastParseError.rawValue
    } else {
      false
    }
  }
}

/// A throwaway host bundle carrying Ballast's shipped Info.plist with a disposable key.
@MainActor
final class Fixture {
  static let packageRoot = URL(filePath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  let root: URL
  let key: Curve25519.Signing.PrivateKey
  let host: Bundle
  /// The host's CFBundleVersion: the shipped one unless overridden, so newer and stale fixtures
  /// follow every release bump.
  let current: Int
  /// The item the last `check` found.
  var found: SUAppcastItem?
  private let bundleIdentifier = "io.github.andyhite.ballast.tests.\(UUID().uuidString)"

  static func shippedInfo() throws -> [String: Any] {
    let data = try Data(contentsOf: packageRoot.appending(path: "Resources/Info.plist"))
    return try #require(
      PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  }

  static func shippedBuild() throws -> Int {
    try #require(Int(shippedInfo()["CFBundleVersion"] as? String ?? ""))
  }

  /// `publicKey` replaces the fixture's own key; `omitsPublicKey` ships none at all. `version`
  /// and `build` stand in for an installed release candidate.
  init(
    publicKey: String? = nil, omitsPublicKey: Bool = false, version: String? = nil,
    build: Int? = nil
  ) throws {
    root = FileManager.default.temporaryDirectory.appending(
      path: "ballast-update-\(UUID().uuidString)")
    let contents = root.appending(path: "Ballast.app/Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info = try Self.shippedInfo()
    current = try build ?? Self.shippedBuild()
    info["CFBundleVersion"] = "\(current)"
    if let version { info["CFBundleShortVersionString"] = version }
    let fixtureKey = Curve25519.Signing.PrivateKey()
    key = fixtureKey
    info["SUPublicEDKey"] =
      omitsPublicKey
      ? nil : publicKey ?? fixtureKey.publicKey.rawRepresentation.base64EncodedString()
    // Sparkle probes running installers by bundle ID, not by preferences domain.
    info["CFBundleIdentifier"] = bundleIdentifier
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: contents.appending(path: "Info.plist"))
    host = try #require(Bundle(url: root.appending(path: "Ballast.app")))
  }

  deinit {
    try? FileManager.default.removeItem(at: root)
    UserDefaults.standard.removePersistentDomain(forName: bundleIdentifier)
  }

  func updater(delegate: (any SPUUpdaterDelegate)?) -> SPUUpdater {
    SPUUpdater(
      hostBundle: host, applicationBundle: host, userDriver: SilentDriver(), delegate: delegate)
  }

  /// One appcast item whose archive is signed with the fixture key.
  func item(build: Int) throws -> String {
    let archive = root.appending(path: "Ballast-\(build).zip")
    let bytes = Data("Ballast build \(build)".utf8)
    try bytes.write(to: archive)
    let signature = try key.signature(for: bytes).base64EncodedString()
    return """
          <item>
            <title>Ballast build \(build)</title>
            <sparkle:version>\(build)</sparkle:version>
            <sparkle:shortVersionString>0.\(build).0</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
            <enclosure url="\(archive.lastPathComponent)" length="\(bytes.count)" type="application/octet-stream" sparkle:edSignature="\(signature)"/>
          </item>
      """
  }

  func feed(items: [String], bundleIdentifier: String? = nil) throws -> URL {
    let url = root.appending(path: "appcast-\(UUID().uuidString).xml")
    try """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
      <channel>
        <title>Ballast</title>
        <sparkle:bundleIdentifier>\(bundleIdentifier ?? self.bundleIdentifier)</sparkle:bundleIdentifier>
    \(items.joined(separator: "\n"))
      </channel>
    </rss>

    """.write(to: url, atomically: true, encoding: .utf8)
    return url
  }

  /// Signs the feed in place with Sparkle's own `sign_update`, the tool releases use.
  func signedFeed(
    items: [String], bundleIdentifier: String? = nil,
    key signingKey: Curve25519.Signing.PrivateKey? = nil
  ) throws -> URL {
    let url = try feed(items: items, bundleIdentifier: bundleIdentifier)
    let tool = Self.packageRoot.appending(path: ".build/artifacts/sparkle/Sparkle/bin/sign_update")
    try #require(
      FileManager.default.isExecutableFile(atPath: tool.path),
      "run swift package resolve to fetch Sparkle's tools")
    let process = Process()
    process.executableURL = tool
    process.arguments = ["--ed-key-file", "-", url.path]
    let input = Pipe()
    process.standardInput = input
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    let seed = (signingKey ?? key).rawRepresentation.base64EncodedString()
    input.fileHandleForWriting.write(Data(seed.utf8))
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0, "sign_update failed")
    return url
  }

  func releaseArchive(version: String, build: Int) -> URL {
    root.appending(path: "Ballast-\(version)-\(build).dmg")
  }

  /// Runs `scripts/appcast`, the release's feed writer, for a disposable release app and DMG
  /// signed with the fixture key. Returns nil when the script refuses and writes no feed.
  func releaseFeed(version: String, build: Int) throws -> URL? {
    let release = root.appending(path: "release-\(UUID().uuidString)")
    let contents = release.appending(path: "Ballast.app/Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info = try Self.shippedInfo()
    info["CFBundleIdentifier"] = bundleIdentifier
    info["CFBundleShortVersionString"] = version
    info["CFBundleVersion"] = "\(build)"
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: contents.appending(path: "Info.plist"))
    let archive = releaseArchive(version: version, build: build)
    try Data("Ballast \(version) build \(build)".utf8).write(to: archive)
    let notes = release.appending(path: "notes.md")
    try "## Fixes\n\n- keep <focus> & order\n".write(to: notes, atomically: true, encoding: .utf8)
    let keyFile = release.appending(path: "key")
    try key.rawRepresentation.base64EncodedString().write(
      to: keyFile, atomically: true, encoding: .utf8)
    let feed = root.appending(path: "appcast-\(UUID().uuidString).xml")
    let process = Process()
    process.executableURL = Self.packageRoot.appending(path: "scripts/appcast")
    process.arguments = [
      "--ed-key-file", keyFile.path, release.appending(path: "Ballast.app").path, archive.path,
      notes.path, feed.path,
    ]
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      #expect(!FileManager.default.fileExists(atPath: feed.path))
      return nil
    }
    return feed
  }

  /// Starts a fresh updater and runs one information-only check. A file under `root` is served
  /// over loopback HTTP, since Sparkle refuses file URLs; any other URL is used as is.
  func check(_ feed: URL) async throws -> Outcome {
    var server: LoopbackServer?
    var url = feed
    if feed.isFileURL {
      let started = try await LoopbackServer(serving: root)
      server = started
      url = URL(string: "http://127.0.0.1:\(started.port)/\(feed.lastPathComponent)")!
    }
    defer { server?.stop() }
    let probe = Probe(feed: url)
    let updater = updater(delegate: probe)
    try updater.start()
    let outcome = await withCheckedContinuation { continuation in
      probe.finished = continuation
      updater.checkForUpdateInformation()
    }
    found = probe.found
    return outcome
  }
}

/// Minimal HTTP/1.1 GET server on 127.0.0.1 for one directory: 200 with the file, else 404.
final class LoopbackServer: Sendable {
  let port: UInt16
  private let listener: NWListener

  init(serving root: URL) async throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { connection in
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
        let request = String(decoding: data ?? Data(), as: UTF8.self)
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let body = try? Data(contentsOf: root.appending(path: String(path.dropFirst())))
        let head =
          body == nil
          ? "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
          : "HTTP/1.1 200 OK\r\nContent-Length: \(body!.count)\r\nConnection: close\r\n\r\n"
        connection.send(
          content: Data(head.utf8) + (body ?? Data()),
          completion: .contentProcessed { _ in connection.cancel() })
      }
    }
    port = try await withCheckedThrowingContinuation { continuation in
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          listener.stateUpdateHandler = nil
          continuation.resume(returning: listener.port!.rawValue)
        case .failed(let error):
          listener.stateUpdateHandler = nil
          continuation.resume(throwing: error)
        default: break
        }
      }
      listener.start(queue: .global())
    }
    self.listener = listener
  }

  func stop() { listener.cancel() }
}

@MainActor
private final class Probe: NSObject, @preconcurrency SPUUpdaterDelegate {
  let feed: URL
  var found: SUAppcastItem?
  var finished: CheckedContinuation<Outcome, Never>?

  init(feed: URL) { self.feed = feed }

  func feedURLString(for updater: SPUUpdater) -> String? { feed.absoluteString }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) { found = item }

  func updater(
    _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
    error: (any Error)?
  ) {
    let outcome: Outcome
    if let found {
      outcome = .found(build: found.versionString)
    } else if let error = error as NSError?, error.code != SUError.noUpdateError.rawValue {
      outcome = .failed(code: error.code, description: error.localizedDescription)
    } else {
      outcome = .upToDate
    }
    finished?.resume(returning: outcome)
    finished = nil
  }
}

/// Information checks never reach the user driver; anything that does gets declined.
private final class SilentDriver: NSObject, SPUUserDriver {
  func show(
    _ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void
  ) {
    reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
  }
  func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
  func showUpdateFound(
    with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
    reply: @escaping (SPUUserUpdateChoice) -> Void
  ) { reply(.dismiss) }
  func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
  func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}
  func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
    acknowledgement()
  }
  func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
    acknowledgement()
  }
  func showDownloadInitiated(cancellation: @escaping () -> Void) { cancellation() }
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
  func showUpdateInFocus() {}
  func dismissUpdateInstallation() {}
}
