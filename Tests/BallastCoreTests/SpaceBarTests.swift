import BallastCore
import CoreGraphics
import Testing

private let laptop: UInt32 = 1
private let external: UInt32 = 2
private let ids = SpaceModel(names: ["One", "Two", "Three", "Four"]).spaceOrder

private func space(_ i: Int, on screen: UInt32?, shown: Bool = false) -> SpaceSummary {
  SpaceSummary(
    id: ids[i], name: ["One", "Two", "Three", "Four"][i], screen: screen, shown: shown,
    focused: shown, layout: .stack)
}

private func window(_ pid: Int32, _ number: Int, _ app: String, _ title: String = "", in i: Int)
  -> WindowSummary
{
  WindowSummary(id: WindowID(pid: pid, number: number), app: app, title: title, space: ids[i])
}

// Two Terminal windows with the same title, an untitled Finder pair, and Safari once.
private let windows = [
  window(10, 1, "Terminal", "zsh", in: 0),
  window(20, 1, "Safari", "Docs", in: 0),
  window(10, 2, "Terminal", "zsh", in: 0),
  window(30, 1, "Finder", in: 2),
  window(30, 2, "Finder", in: 2),
  window(10, 3, "Terminal", "build", in: 3),
]

@Suite struct SpaceBarTests {
  @Test func listsOnlyThisDisplaysSpacesInGlobalOrderWithEmptyOnesKept() {
    let spaces = [
      space(0, on: laptop, shown: true), space(1, on: external), space(2, on: laptop),
      space(3, on: external, shown: true),
    ]
    let entries = SpaceBar.entries(for: laptop, spaces: spaces, windows: windows)
    #expect(entries.map(\.id) == [ids[0], ids[2]])
    #expect(entries.map(\.space.shown) == [true, false])
    let other = SpaceBar.entries(for: external, spaces: spaces, windows: windows)
    #expect(other.map(\.id) == [ids[1], ids[3]])
    #expect(other[0].apps.isEmpty)
    #expect(other[0].contents == "No windows")
  }

  @Test func groupsDuplicateAppsInSpaceOrderWithDistinctLabels() {
    let entries = SpaceBar.entries(
      for: laptop, spaces: [space(0, on: laptop), space(2, on: laptop)], windows: windows)
    let one = entries[0]
    #expect(one.apps.map(\.app) == ["Terminal", "Safari"])
    #expect(one.apps[0].windows.map(\.id) == [windows[0].id, windows[2].id])
    #expect(one.apps[0].windows.map(\.label) == ["Terminal — zsh (1)", "Terminal — zsh (2)"])
    #expect(one.apps[1].windows.map(\.label) == ["Safari — Docs"])
    #expect(one.contents == "Terminal, 2 windows; Safari")
    #expect(entries[1].apps[0].windows.map(\.label) == ["Finder (1)", "Finder (2)"])
    // The App Bar gives each of those windows the number the Space menu gives it.
    let suffixes = AppBar.labels(windows.filter { $0.space == ids[2] }).map { $0.suffix(3) }
    #expect(suffixes == entries[1].apps[0].windows.map { $0.label.suffix(3) })
  }

  @Test func mixedAppsKeepSpaceOrderNumbersInEveryMenu() {
    let docs = [
      window(10, 1, "Preview", "Doc", in: 0),
      window(20, 1, "TextEdit", "Doc", in: 0),
      window(10, 2, "Preview", "Doc", in: 0),
    ]
    let labels = AppBar.labels(docs)
    #expect(labels == ["Doc (1)", "Doc (2)", "Doc (3)"])
    let details = zip(docs, labels).map { AppBar.detail($0, label: $1) }
    #expect(details == ["Preview: Doc (1)", "TextEdit: Doc (2)", "Preview: Doc (3)"])
    let groups = SpaceBar.entries(spaces: [space(0, on: laptop)], windows: docs)[0].apps
    #expect(groups[0].windows.map(\.label) == ["Preview — Doc (1)", "Preview — Doc (3)"])
    #expect(groups[1].windows.map(\.label) == ["TextEdit — Doc (2)"])
  }

  @Test func reservesLiteralNumbersEvenWhenOnlyOneSurfaceCollides() {
    let docs = [
      window(10, 1, "Preview", "Doc", in: 0),
      window(20, 1, "TextEdit", "Doc", in: 0),
      window(30, 1, "Preview — Doc (1)", in: 0),
      window(40, 1, "Notes", "Doc (3)", in: 0),
    ]
    #expect(AppBar.labels(docs) == ["Doc (2)", "Doc (4)", "Preview — Doc (1)", "Doc (3)"])
    #expect(
      SpaceBar.labeled(docs).map(\.label)
        == ["Preview — Doc (2)", "TextEdit — Doc (4)", "Preview — Doc (1)", "Notes — Doc (3)"])
  }

  @Test func everyWindowOfEveryDisplayAppearsExactlyOnce() {
    let spaces = [
      space(0, on: laptop), space(1, on: external), space(2, on: laptop), space(3, on: external),
    ]
    let all = [laptop, external].flatMap {
      SpaceBar.entries(for: $0, spaces: spaces, windows: windows)
        .flatMap { $0.apps.flatMap(\.windows).map(\.id) }
    }
    #expect(all.count == windows.count)
    #expect(Set(all) == Set(windows.map(\.id)))
  }

  /// Undocking moves every Space to the laptop: its bar then lists all four, in global order,
  /// each once, with the windows it had; docking again splits them back.
  @Test func dockingRedrawsDestinationsWithoutDuplicatesOrReordering() {
    let docked = [
      space(0, on: laptop, shown: true), space(1, on: external, shown: true),
      space(2, on: laptop), space(3, on: external),
    ]
    let undocked = [
      space(0, on: laptop, shown: true), space(1, on: laptop), space(2, on: laptop),
      space(3, on: laptop),
    ]
    let alone = SpaceBar.entries(for: laptop, spaces: undocked, windows: windows)
    #expect(alone.map(\.id) == ids)
    #expect(SpaceBar.entries(for: external, spaces: undocked, windows: windows).isEmpty)
    #expect(alone[3].apps.flatMap(\.windows).map(\.id) == [windows[5].id])
    let again = SpaceBar.entries(for: laptop, spaces: docked, windows: windows)
    #expect(again.map(\.id) == [ids[0], ids[2]])
    #expect(again.flatMap { $0.apps.flatMap(\.windows) }.count == 5)
  }

  /// The menu bar's Spaces menu: every Space in global order, whatever display it is on or
  /// whether any, the shown ones selected, each listing its windows.
  @Test func menuBarListsEverySpaceWithItsWindows() {
    let spaces = [
      space(0, on: laptop, shown: true), space(1, on: nil), space(2, on: external),
      space(3, on: external, shown: true),
    ]
    let entries = SpaceBar.entries(spaces: spaces, windows: windows)
    #expect(entries.map(\.id) == ids)
    #expect(entries.map(\.space.shown) == [true, false, false, true])
    #expect(entries[1].contents == "No windows")
    // Grouped by app within each Space: both Terminals of One, then Safari.
    #expect(
      entries.flatMap { $0.apps.flatMap(\.windows).map(\.id) }
        == [0, 2, 1, 3, 4, 5].map { windows[$0].id })
  }

  private let a = WindowID(pid: 1, number: 1)
  private let b = WindowID(pid: 1, number: 2)
  private let c = WindowID(pid: 1, number: 3)
  private let area = CGRect(x: 100, y: 50, width: 200, height: 100)

  @Test func previewNormalizesToTheWorkAreaFromTheTopLeft() {
    var arrangement = Arrangement(workArea: area)
    arrangement.tiles = [WindowFrame(a, CGRect(x: 100, y: 50, width: 100, height: 100))]
    #expect(
      SpaceSummary.preview(arrangement, focus: nil)
        == [WindowFrame(a, CGRect(x: 0, y: 0, width: 0.5, height: 1))])
  }

  @Test func previewPutsFloatsAndTheRaisedWindowInFrontAndClipsToTheWorkArea() {
    var arrangement = Arrangement(workArea: area)
    arrangement.tiles = [WindowFrame(a, area), WindowFrame(b, area)]
    arrangement.raised = a
    arrangement.floats = [WindowFrame(c, CGRect(x: 250, y: 0, width: 200, height: 100))]
    let preview = SpaceSummary.preview(arrangement, focus: nil)
    #expect(preview.map(\.window) == [b, c, a])
    #expect(preview[1].frame == CGRect(x: 0.75, y: 0, width: 0.25, height: 0.5))
  }

  @Test func previewShowsOnlyTheFocusedOverflowWindowAndDropsOffScreenFloats() {
    var arrangement = Arrangement(workArea: area)
    arrangement.tiles = [WindowFrame(a, area)]
    arrangement.overflow = [b, c]
    arrangement.floats = [WindowFrame(c, CGRect(x: 900, y: 900, width: 50, height: 50))]
    #expect(SpaceSummary.preview(arrangement, focus: b).map(\.window) == [a, b])
    #expect(SpaceSummary.preview(arrangement, focus: nil).map(\.window) == [a])
    #expect(SpaceSummary.preview(Arrangement(workArea: .zero), focus: a).isEmpty)
  }
}
