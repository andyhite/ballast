import BallastCore
import Testing

@Suite struct WindowNameTests {
  private let first = WindowID(pid: 7, number: 10)
  private let second = WindowID(pid: 7, number: 11)
  private let spaces = SpaceModel(names: ["Work", "Home"]).spaceOrder

  private func space(_ index: Int, screen: UInt32, focused: Bool = true) -> SpaceSummary {
    SpaceSummary(
      id: spaces[index], name: "Space", screen: screen, shown: focused, focused: focused,
      layout: .stack)
  }

  @Test func keyboardRenameTargetsOnlyTheFocusedWindowAndLeavesTheRealTitleForRules() throws {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 7, listed: [first, second], alive: nil)
    func windows(_ title: String) -> [WindowSummary] {
      [first, second].map { id in
        WindowSummary(
          id: id, app: "Tern", title: id == first ? "shell" : title, name: tracker.name(of: id),
          space: spaces[0], active: id == second)
      }
    }
    let action = try #require(ShortcutAction.named("rename-window"))
    #expect(action.action == .renameFocusedWindow)
    let displays = [space(0, screen: 1)]
    let before = windows("shell")
    #expect(AppBar.labels(before) == ["shell", "shell (2)"])
    let target = try #require(WindowMenu(spaces: displays, windows: before)?.window.name)
    #expect(target.window == second && target.nickname == nil)
    tracker.rename(target, to: "  Build server\n")
    #expect(AppBar.labels(windows("shell")) == ["shell", "Build server"])
    let current = windows("logs")
    let menu = try #require(WindowMenu(spaces: displays, windows: current))
    #expect(menu.title.contains("Build server — Tern — logs"))
    #expect(menu.window.title == "logs")
    #expect(AppBar.labels(current) == ["shell", "Build server"])
    let rule = Configuration.AppRule(
      bundleID: "app", policy: .ignore,
      match: .init(field: .title, comparison: .equals, value: "logs"))
    #expect(Configuration.defaults.wouldApply(rule, title: menu.window.title, identifier: nil))
    let seeded = try #require(menu.window.name)
    #expect(seeded.nickname == "Build server")
    #expect(tracker.rename(seeded, to: nil) == false)
    #expect(tracker.name(of: second) == seeded)
    #expect(tracker.rename(target, to: "Stale edit") == false)
    tracker.rename(seeded, to: " \t\n")
    #expect(AppBar.labels(windows("logs")) == ["shell", "logs"])
    let cleared = try #require(tracker.name(of: second))
    tracker.rename(cleared, to: "Again")
    let renamed = try #require(tracker.name(of: second))
    #expect(renamed.nickname == "Again")
    tracker.rename(renamed, to: "")
    #expect(tracker.name(of: second)?.nickname == nil)
  }

  @Test func nicknameFollowsOrderMoveHidingAndDisplayChanges() throws {
    var tracker = WindowTracker()
    var model = SpaceModel(names: ["Work", "Home"])
    model.apply(tracker.reconcile(pid: 7, listed: [first, second], alive: nil))
    let target = try #require(tracker.name(of: second))
    tracker.rename(target, to: "Docs")
    model.reorder(second, to: 0)
    func summaries() -> [WindowSummary] {
      model.spaces.flatMap { space in
        space.windows.map { id in
          WindowSummary(
            id: id, app: "Safari", title: "Tab", name: tracker.name(of: id), space: space.id,
            listed: tracker.listed.contains(id), concealed: space.id != model.focusedSpace)
        }
      }
    }
    #expect(AppBar.labels(summaries()) == ["Docs", "Tab"])
    model.move(second, to: spaces[1])
    model.apply(tracker.reconcile(pid: 7, listed: [first], alive: [first, second]))
    for screen: UInt32 in [2, 1, 2] {
      let entries = SpaceBar.entries(
        for: screen, spaces: [space(0, screen: 1), space(1, screen: screen, focused: false)],
        windows: summaries())
      let entry = try #require(entries.first { $0.id == spaces[1] })
      let item = try #require(entry.apps.first?.windows.first)
      #expect(item.id == second && !item.window.listed && item.window.concealed)
      #expect(item.label == "Docs — Safari — Tab")
      #expect(entry.contents.contains(item.label))
    }
    tracker.reconcile(pid: 7, listed: nil, alive: [], replaced: [second])
    tracker.reconcile(pid: 7, listed: [first], alive: [first])
    tracker.reconcile(pid: 7, listed: [second, first], alive: [second, first])
    #expect(AppBar.labels(summaries()) == ["Tab", "Docs"])
  }

  @Test(arguments: ["close", "quit", "replacement"])
  func reuseRejectsEvenAnEditorOpenedBeforeTheFirstRename(_ reason: String) throws {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 7, listed: [first], alive: nil)
    let initial = try #require(tracker.name(of: first))
    tracker.rename(initial, to: "Private")
    let named = try #require(tracker.name(of: first))
    if reason == "replacement" {
      tracker.reconcile(pid: 7, listed: [first], alive: [first], replaced: [first])
    } else {
      if reason == "quit" {
        tracker.retainApps([])
      } else {
        for _ in 0..<WindowTracker.closureMisses {
          tracker.reconcile(pid: 7, listed: [], alive: [])
        }
      }
      #expect(tracker.name(of: first) == nil)
      #expect(tracker.rename(named, to: "Closed") == false)
      tracker.reconcile(pid: 7, listed: [first], alive: nil)
    }
    let new = try #require(tracker.name(of: first))
    #expect(new.nickname == nil)
    #expect(tracker.rename(initial, to: "Wrong window") == false)
    tracker.rename(new, to: "Private")
    #expect(tracker.rename(named, to: "") == false)
    #expect(tracker.name(of: first)?.nickname == "Private")
  }

  @Test func longDuplicateNamesKeepFullHelpAndDistinctCompactLabels() throws {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 7, listed: [first, second], alive: nil)
    let long = String(repeating: "café ", count: 80) + "work"
    let windows = try [first, second].map { id in
      let target = try #require(tracker.name(of: id))
      tracker.rename(target, to: long)
      return WindowSummary(
        id: id, app: "Tern", title: "build", name: tracker.name(of: id), space: spaces[0],
        overflowed: true)
    }
    let labels = AppBar.labels(windows)
    #expect(labels == [long, "\(long) (2)"])
    let detail = AppBar.detail(windows[1], label: labels[1])
    #expect(detail == "\(long) — Tern — build — Off screen (2)")
    let compact = WindowSummary.menuText(detail)
    #expect(compact.count <= 64 && compact.hasPrefix("café") && compact.hasSuffix("Off screen (2)"))
    let entries = SpaceBar.entries(spaces: [space(0, screen: 1)], windows: windows)
    let items = try #require(entries.first?.apps.first?.windows)
    #expect(items.map { WindowSummary.menuText($0.label).suffix(3) } == ["(1)", "(2)"])
  }
}
