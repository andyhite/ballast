import BallastCore
import Foundation
import Testing

@Suite struct IntroductionTests {
  private func directory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "ballast-intro-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  @Test func freshLaunchShowsUntilCompleted() throws {
    let dir = try directory()
    let intro = Introduction(url: dir.appending(path: "introduction.json"))
    #expect(intro.shouldShowOnLaunch(existingInstall: false))
    #expect(intro.shouldShowOnLaunch(existingInstall: false))  // a launch alone completes nothing
    try intro.complete(.finished)
    #expect(!intro.shouldShowOnLaunch(existingInstall: false))
  }

  /// The first launch writes the configuration, so a launch that ends with the guide still
  /// open (a crash, a force quit, a power loss) looks like an existing install afterwards.
  @Test func guideLeftOpenShowsAgainOnAnExistingInstallUntilClosed() throws {
    let dir = try directory()
    let url = dir.appending(path: "introduction.json")
    #expect(Introduction(url: url).shouldShowOnLaunch(existingInstall: false))
    #expect(Introduction(url: url).shouldShowOnLaunch(existingInstall: true))
    #expect(Introduction(url: url).shouldShowOnLaunch(existingInstall: true))
    try Introduction(url: url).complete(.skipped)
    #expect(!Introduction(url: url).shouldShowOnLaunch(existingInstall: true))
    // The first way it ended stays, as for a guide reopened from the menu.
    let first = try Data(contentsOf: url)
    try Introduction(url: url).complete(.finished)
    #expect(try Data(contentsOf: url) == first)
  }

  @Test func skipPersistsAcrossRelaunch() throws {
    let dir = try directory()
    let url = dir.appending(path: "nested/introduction.json")
    try Introduction(url: url).complete(.skipped)
    #expect(!Introduction(url: url).shouldShowOnLaunch(existingInstall: false))
  }

  @Test func existingInstallNeverSeesTheGuideAndIsRecorded() throws {
    let dir = try directory()
    let url = dir.appending(path: "introduction.json")
    #expect(!Introduction(url: url).shouldShowOnLaunch(existingInstall: true))
    // Recorded, so removing the configuration later does not turn it into a fresh install.
    #expect(!Introduction(url: url).shouldShowOnLaunch(existingInstall: false))
  }

  @Test func reopenedGuideKeepsTheFirstOutcome() throws {
    let dir = try directory()
    let url = dir.appending(path: "introduction.json")
    let intro = Introduction(url: url)
    try intro.complete(.finished)
    let first = try Data(contentsOf: url)
    try intro.complete(.skipped)
    #expect(try Data(contentsOf: url) == first)
  }

  @Test func unreadableRecordIsKeptAndNeverShownOver() throws {
    let dir = try directory()
    let url = dir.appending(path: "introduction.json")
    try Data("not json".utf8).write(to: url)
    let intro = Introduction(url: url)
    #expect(!intro.shouldShowOnLaunch(existingInstall: false))
    try intro.complete(.finished)
    #expect(try Data(contentsOf: url) == Data("not json".utf8))
  }

  @Test func completionLeavesPreferencesAlone() throws {
    let dir = try directory()
    let config = dir.appending(path: "config.json")
    var store = ConfigurationStore(url: config)
    try store.load()
    let saved = try Data(contentsOf: config)
    try Introduction(url: dir.appending(path: "introduction.json")).complete(.finished)
    #expect(try Data(contentsOf: config) == saved)
    #expect(Introduction.defaultURL != ConfigurationStore.defaultURL)
    #expect(Introduction.defaultURL != RecoveryStore.defaultURL)
  }
}
