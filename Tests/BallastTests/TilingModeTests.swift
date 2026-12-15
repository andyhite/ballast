import BallastCore
import Testing

@testable import Ballast

@Suite struct TilingModeTests {
  @Test func pauseKeepsOnlyResumeAndNeverOverridesAccess() throws {
    var access = AccessGate()
    let update = UpdateRelaunch()
    var mode = TilingMode.active
    #expect(mode.toggled(access: access, update: update) == nil)
    #expect(access.update(trusted: true) == true)
    let toggle = Configuration.Shortcut(
      action: ShortcutAction.tilingToggle.name, keys: "ctrl+opt+j")
    var config = Configuration.defaults
    config.shortcuts.append(toggle)
    let saved = try Configuration.parse(config.encoded())
    for _ in 0..<3 {
      mode = try #require(mode.toggled(access: access, update: update))
      #expect(mode == .restoring)
      #expect(mode.shortcuts(saved.shortcuts).isEmpty)
      #expect(mode.toggled(access: access, update: update) == nil)
      mode = .paused([])
      #expect(mode.status == "Tiling Paused")
      #expect(mode.shortcuts(saved.shortcuts) == [toggle])
      #expect(access.update(trusted: false) == true)
      #expect(access.state == .suspended)
      #expect(mode.toggled(access: access, update: update) == nil)
      #expect(access.update(trusted: true) == true)
      #expect(mode.shortcuts(saved.shortcuts) == [toggle])
      mode = try #require(mode.toggled(access: access, update: update))
      #expect(mode.status == nil)
      #expect(mode.shortcuts(saved.shortcuts) == config.shortcuts)
    }
  }

  @Test func deferredAndCancelledUpdatesAllowManualResumeOnlyAfterRestoration() {
    var access = AccessGate()
    #expect(access.update(trusted: true) == true)
    var update = UpdateRelaunch()
    let paused = TilingMode.paused(["Editor #2"])
    #expect(update.requested() == .restore)
    #expect(paused.toggled(access: access, update: update) == nil)
    #expect(update.restored(.hidden(["Editor #2"])) == .resume)
    #expect(update.deferral?.contains("Editor #2") == true)
    #expect(update.deferral?.contains("Retry Restore") == true)
    #expect(paused.toggled(access: access, update: update) == .active)
    #expect(update.requested() == .restore)
    #expect(update.restored(.shown) == .install)
    #expect(paused.toggled(access: access, update: update) == nil)
    #expect(update.cancelled() == .resume)
    #expect(paused.toggled(access: access, update: update) == .active)
  }
}
