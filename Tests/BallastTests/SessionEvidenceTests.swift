import ApplicationServices
import BallastCore
import CryptoKit
import Foundation
import Testing

@testable import Ballast

@Suite struct SessionEvidenceTests {
  private let bundle = "org.example.SecretEditor"
  private let document = "file:///Users/Pat/Confidential%20budget.pdf"
  private let secret = SymmetricKey(data: Data(repeating: 71, count: 32))
  private let original = WindowKey(pid: 8, started: 11, number: 42)

  private func identity(
    _ value: String?, window: WindowKey? = nil, app: String? = nil, key: SymmetricKey? = nil
  ) throws -> SessionMatcher.Identity {
    let live = window ?? original
    let batch = SessionEvidence.collect(
      enabled: true, listed: [live.id], loadKey: { key ?? secret },
      bundleID: { _ in app ?? bundle },
      windowKey: { _ in live },
      read: { _, attribute in
        #expect(attribute == kAXDocumentAttribute)
        return value
      })
    return try #require(batch?[live])
  }

  @Test func tabEvidenceReadsTheDocumentOfTheKeyedHostAndSkipsListingGaps() throws {
    let first = WindowKey(pid: original.pid, started: original.started, number: 41)
    var routes = NativeTabRouting<String>(pid: first.pid)
    var reads: [WindowID] = []
    func observe(_ listed: [WindowID]?) -> [WindowKey: SessionMatcher.Identity]? {
      _ = routes.reconcile(listed: listed, alive: [first.id, original.id]) { _ in "bar" }
      return SessionEvidence.collect(
        enabled: true, listed: Set(routes.listed), loadKey: { secret }, bundleID: { _ in bundle },
        windowKey: { tile in
          routes.recoveryTarget(of: tile).map {
            WindowKey(pid: $0.pid, started: original.started, number: $0.number)
          }
        },
        read: { host, attribute in
          #expect(attribute == kAXDocumentAttribute)
          reads.append(host)
          return host == original.id ? document : nil
        })
    }
    let firstIdentity = try identity(nil)
    let selected = try identity(document)
    #expect(observe([first.id]) == [first: firstIdentity])
    #expect(observe([original.id]) == [original: selected])
    #expect(observe(nil) == [:])
    #expect(observe([]) == [:])
    #expect(routes.recoveryTarget(of: first.id) == original.id)
    #expect(observe([original.id]) == [original: selected])
    #expect(reads == [first.id, original.id, original.id])
  }

  @Test func reopenedDocumentMatchesButRecycledNumbersDoNot() throws {
    let other = WindowKey(pid: 90, started: 200, number: 17)
    let saved = try identity(document)
    let reopened = try identity("file:///Users/Pat/%43onfidential%20budget.pdf", window: other)
    let recycled = try identity("file:///Users/Pat/Other.pdf")
    #expect(reopened == saved)
    #expect(recycled.app == saved.app)
    #expect(recycled.document != saved.document)

    let space = Configuration.defaults.spaceOrder[0]
    let now = Date(timeIntervalSince1970: 300)
    let record = SessionMatcher.Record(
      id: UUID(), identity: saved, space: space, floating: true, lastSeen: now)
    let rule = Adoption.place(space: space, floating: false)
    let plan = SessionMatcher.plan(
      records: [record],
      arrivals: [
        .init(key: original, identity: recycled, placement: .ordinary(rule)),
        .init(key: other, identity: reopened, placement: .ordinary(rule)),
      ], completeApps: [saved.app], spaces: [space], now: now)
    #expect(plan.claims == [record.id: other])
    #expect(plan.decisions[original] == .adopt(rule))
  }

  @Test(arguments: [
    "file:///System/Volumes/Data/private/var/folders/xx/abc123/T/Preview.pdf",
    "file:///System/Volumes/Data/var/folders/xx/abc123/T/Preview.pdf",
    "file:///Users/Pat/Downloads/Report.pdf.download/Report.pdf",
    "file:///Users/Pat/Downloads/Report.pdf%2EDOWNLOAD/Contents/Report.pdf",
  ])
  func reusedTemporaryPathsCannotClaimPlacement(_ url: String) throws {
    let other = WindowKey(pid: 90, started: 200, number: 17)
    let saved = try identity(url)
    let reopened = try identity(url, window: other)
    #expect(saved.document == nil)
    #expect(reopened.document == nil)

    let space = Configuration.defaults.spaceOrder[0]
    let now = Date(timeIntervalSince1970: 300)
    let record = SessionMatcher.Record(
      id: UUID(), identity: saved, space: space, floating: true, lastSeen: now)
    let rule = Adoption.place(space: space, floating: false)
    let plan = SessionMatcher.plan(
      records: [record],
      arrivals: [.init(key: other, identity: reopened, placement: .ordinary(rule))],
      completeApps: [saved.app], spaces: [space], now: now)
    #expect(plan.claims.isEmpty)
    #expect(plan.decisions[other] == .adopt(rule))
  }

  @Test(arguments: [
    "Notes.rtfd", "Song.logicx", "App.xcodeproj", "Edit.fcpbundle",
  ])
  func packageWithTrailingSlashMatchesTheFlatPath(_ name: String) throws {
    let flat = try identity("file:///Users/Pat/Docs/\(name)")
    #expect(flat.document != nil)
    #expect(try identity("file:///Users/Pat/Docs/\(name)/").document == flat.document)
  }

  @Test(arguments: [
    "file:///Users/Pat/Folder/", "file:///Users/Pat/a//b", "file:///Users/Pat/Notes.rtfd//",
    "file:///Users/Pat/Notes.rtfd/./", "file:///Users/Pat/.rtfd/",
    "file:///Users/Pat/Downloads/Notes.rtfd.download/", "file:///Users/Pat/Notes.rtfd/%00",
    "file:///Users/Pat/.Trash/Notes.rtfd/", "file:///Users/Pat/Folder.txt/",
    "file:///Applications/Editor.app/", "file:///Users/Pat/Docs/../Notes.rtfd/",
    "file:///Users/Pat/Library/Autosave%20Information/Notes.rtfd/",
    "file:///tmp/Notes.rtfd/", "file:///Users/Pat/a//Notes.rtfd/",
  ])
  func nonDocumentDirectoriesAndMalformedPathsStayRejected(_ url: String) throws {
    #expect(try identity(url).document == nil)
  }

  @Test func fingerprintsArePrivateKeyedAndScoped() throws {
    let one = try identity(document)
    let other = try identity(document, app: "org.example.OtherEditor")
    let rotated = try identity(document, key: SymmetricKey(data: Data(repeating: 72, count: 32)))
    let doc = try #require(one.document)
    #expect(Set([one.app, other.app, rotated.app]).count == 3)
    #expect(Set([one.document, other.document, rotated.document]).count == 3)
    let window = SessionEvidence.fingerprint(
      .durableWindow, bundle: bundle, value: "/Users/Pat/Confidential budget.pdf", key: secret)
    #expect(Set([one.app, doc, window]).count == 3)
    #expect(one.durableWindow == nil)
    for bytes in [one.app, doc] {
      #expect(bytes.count == 32)
      for source in [bundle, "Confidential", "/Users/Pat", "file:///", "GGGGGGGG"] {
        #expect(bytes.range(of: Data(source.utf8)) == nil)
      }
    }
    var output = ""
    dump(one, to: &output)
    #expect(Mirror(reflecting: one).children.isEmpty)
    #expect(!output.contains(doc.base64EncodedString()))
    #expect(!String(reflecting: one).contains(bundle))
  }

  @Test func uncertainValuesLeaveTheAppUnresolved() throws {
    let missing = try identity(nil)
    #expect(missing.document == nil)
    #expect(missing.durableWindow == nil)
    for value in [
      "", "AXWindow", "AXStandardWindow", "NSWindow", "Editor.DocumentWindowController",
      "42", "window-1", "8B793D3D-F854-49A1-83EE-531F125A0307", "Untitled", "Title edited",
      "/Users/Pat/Confidential budget.pdf", "https://example.org/browser/tab", "about:blank",
      "file:relative", "file://server/share/document", "file:////host/share", "file:///",
      "file:///tmp/note", "file:///private/var/folders/xx/note", "file:///var/tmp/note",
      "file:///Users/Pat/Library/Containers/app/Data/tmp/note",
      "file:///Users/Pat/Library/Autosave%20Information/Untitled", "file:///Users/Pat/note.tmp",
      "file:///.file/id=123.45", "file:///Users/Pat/%2e%2e/note", "file:///Users/Pat/%00note",
      "file:///Users/Pat/note%2Fcopy", "file:///Users/Pat/%xy", document + "#page=2",
      document + "?session=42", document + String(repeating: "x", count: 4096),
    ] {
      #expect(try identity(value) == missing)
    }
  }

  @Test func titleChangesAndGenericAXIDsAreNotReadEvenWhenTheDocumentIsMissing() throws {
    for title in ["Old title", "New title"] {
      let attributes = [kAXTitleAttribute: title, kAXIdentifierAttribute: "editor-42"]
      var reads: [String] = []
      let batch = SessionEvidence.collect(
        enabled: true, listed: [original.id], loadKey: { secret }, bundleID: { _ in bundle },
        windowKey: { _ in original },
        read: { _, name in
          reads.append(name)
          return attributes[name]
        })
      #expect(reads == [kAXDocumentAttribute])
      #expect(try batch?[original] == identity(nil))
    }
  }

  @Test func disabledUnavailableAndOversizedPassesDoNotInspectWindows() {
    var loads = 0
    var reads = 0
    func collect(_ enabled: Bool, _ key: SymmetricKey?, _ count: Int) -> Bool {
      let listed = Set((1...count).map { WindowID(pid: 42, number: $0) })
      return SessionEvidence.collect(
        enabled: enabled, listed: listed,
        loadKey: {
          loads += 1
          return key
        }, bundleID: { _ in bundle },
        windowKey: { WindowKey(pid: $0.pid, started: 1, number: $0.number) },
        read: { _, _ in
          reads += 1
          return document
        }) != nil
    }
    #expect(!collect(false, secret, 1))
    #expect(!collect(true, secret, SessionEvidence.windowLimit + 1))
    #expect(loads == 0)
    #expect(!collect(true, nil, 1))
    #expect(!collect(true, SymmetricKey(data: Data([1])), 1))
    #expect(reads == 0)
    #expect(collect(true, secret, SessionEvidence.windowLimit))
    #expect(reads == SessionEvidence.windowLimit)
    #expect(loads == 3)
  }

  @Test func timeoutCoolsOnlyThatOwnerAndMissingAppSkipsAX() throws {
    let gate = OwnerGate(clock: { 100 })
    let listed: Set<WindowID> = [
      original.id, WindowID(pid: 8, number: 43), WindowID(pid: 9, number: 44),
      WindowID(pid: 10, number: 45), WindowID(pid: 11, number: 46),
    ]
    var calls: [Int32: Int] = [:]
    let batch = SessionEvidence.collect(
      enabled: true, listed: listed, loadKey: { secret },
      bundleID: { [8: bundle, 9: "com.example.Reader", 11: " "][$0] },
      windowKey: { WindowKey(pid: $0.pid, started: 11, number: $0.number) },
      read: { id, _ in
        try? gate.ask(id.pid) { () -> Result<String, FrameError> in
          calls[id.pid, default: 0] += 1
          return id.pid == 8 ? .failure(.unresponsive) : .success(document)
        }.get()
      })
    let identities = try #require(batch)
    #expect(calls == [8: 1, 9: 1])
    #expect(identities.count == 3)
    #expect(identities[original]?.document == nil)
    #expect(identities.values.compactMap(\.document).count == 1)
  }
}
