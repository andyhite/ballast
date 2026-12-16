import BallastCore
import Testing

@Suite struct OverviewTests {
  private let ids = SpaceModel(names: ["A", "B", "C", "D"]).spaceOrder

  private func space(_ i: Int, on screen: UInt32?) -> SpaceSummary {
    SpaceSummary(
      id: ids[i], name: ["Alpha", "Beta", "Gamma", "Delta"][i], screen: screen,
      shown: i == 0, focused: i == 0, layout: .stack)
  }

  private func win(
    _ n: Int, _ app: String = "App", _ title: String = "", in i: Int, name: WindowName? = nil,
    listed: Bool = true, concealed: Bool = false, floating: Bool = false, overflowed: Bool = false
  ) -> WindowSummary {
    WindowSummary(
      id: id(n), app: app, title: title, name: name, space: ids[i],
      listed: listed, concealed: concealed, floating: floating, overflowed: overflowed)
  }

  private func id(_ n: Int) -> WindowID { WindowID(pid: 1, number: n) }

  private var placement: DisplayPlacement? {
    func display(_ id: UInt32, _ x: Double, builtIn: Bool = false) -> DisplayDescriptor {
      DisplayDescriptor(
        id: id, isBuiltIn: builtIn, frame: DisplayFrame(x: x, y: 0, width: 100, height: 100))
    }
    let screens = [display(7, 0, builtIn: true), display(9, 300), display(12, 100)]
    guard case .recognized(let result) = SetupRecognizer.recognize(screens) else { return nil }
    return result
  }

  private func ids(of overview: Overview) -> [WindowID] {
    overview.displays.flatMap { $0.sections.flatMap { $0.windows.map(\.id) } }
  }

  @Test func ordersDisplaysBySetupRolesAndSpacesAndWindowsInInputOrder() throws {
    let p = try #require(placement)
    let spaces = [space(3, on: 9), space(1, on: 7), space(2, on: 12), space(0, on: 9)]
    let other = WindowSummary(id: WindowID(pid: 2, number: 1), app: "Safari", space: ids[3])
    let windows = [
      win(3, "Tern", "shell", in: 3), other, win(1, "Tern", "shell", in: 3),
      win(4, "Tern", "shell", in: 1), win(5, in: 2), win(6, in: 0),
    ]
    let overview = Overview(placement: p, spaces: spaces, windows: windows)
    try #require(overview.displays.map(\.id) == [7, 12, 9])
    #expect(overview.displays.map(\.title) == p.setup.roles.map { p.setup.title(of: $0) })
    #expect(overview.displays[2].sections.map(\.id) == [ids[3], ids[0]])
    #expect(ids(of: overview) == [id(4), id(5), id(3), other.id, id(1), id(6)])
    #expect(overview.selection == id(4))
    let duplicates = Overview(
      placement: p, spaces: spaces, windows: windows, query: "SHELL", selection: id(1))
    #expect(ids(of: duplicates) == [id(4), id(3), id(1)])
    #expect(duplicates.selection == id(1))
  }

  @Test func unknownHandlesAndNilFollowInFirstSpaceAppearanceOrderWithTitles() throws {
    let p = try #require(placement)
    let spaces = [space(0, on: 55), space(1, on: nil), space(2, on: 7), space(3, on: 44)]
    let windows = (0..<4).map { win($0 + 1, in: $0) }
    let overview = Overview(placement: p, spaces: spaces, windows: windows)
    #expect(overview.displays.map(\.id) == [7, 55, nil, 44])
    #expect(overview.displays.allSatisfy { !$0.title.isEmpty })
  }

  @Test func withoutPlacementDisplaysFollowFirstSpaceAppearance() throws {
    let spaces = [space(0, on: 30), space(1, on: 10), space(2, on: 30)]
    let windows = (0..<3).map { win($0 + 1, in: $0) }
    let overview = Overview(placement: nil, spaces: spaces, windows: windows)
    try #require(overview.displays.map(\.id) == [30, 10])
    #expect(overview.displays.allSatisfy { !$0.title.isEmpty })
    #expect(overview.displays[0].sections.map(\.id) == [ids[0], ids[2]])
    let filtered = Overview(
      placement: nil, spaces: spaces, windows: windows, excluding: windows[0].id)
    #expect(filtered.displays.map(\.id) == [30, 10])
    #expect(ids(of: filtered) == [id(3), id(2)])
  }

  @Test func includesFloatsOverflowAndHiddenMembersEvenDuringAMissedListing() {
    let spaces = [space(0, on: 1), space(1, on: 1)]
    let windows = [
      win(1, in: 0), win(2, in: 0, floating: true), win(3, in: 0, overflowed: true),
      win(4, in: 1, concealed: true), win(5, in: 0, listed: false),
    ]
    let overview = Overview(placement: nil, spaces: spaces, windows: windows)
    #expect(ids(of: overview) == [id(1), id(2), id(3), id(5), id(4)])
  }

  @Test func searchesNicknameRealTitleAppAndSpaceWithoutLosingAccessibleText() throws {
    var tracker = WindowTracker()
    tracker.reconcile(pid: 1, listed: [id(1)], alive: nil)
    let target = try #require(tracker.name(of: id(1)))
    tracker.rename(target, to: "Build Server")
    let spaces = [space(0, on: 1), space(1, on: 1)]
    let windows = [
      win(1, "Tern", "logs", in: 0, name: tracker.name(of: id(1))),
      win(2, "Safari", "Docs", in: 1), win(3, "Mail", "Inbox", in: 1),
    ]
    func search(_ query: String) -> Overview {
      Overview(placement: nil, spaces: spaces, windows: windows, query: query)
    }
    func found(_ query: String) -> [WindowID] { ids(of: search(query)) }
    let named = search("build SERVER")
    #expect(ids(of: named) == [id(1)])
    let row = try #require(named.displays.first?.sections.first?.windows.first)
    #expect(row.label == "Build Server — Tern — logs")
    #expect(found("tErN") == [id(1)])
    #expect(found("LOGS") == [id(1)])
    #expect(found("safari") == [id(2)])
    #expect(found("beta") == [id(2), id(3)])
  }

  @Test func prunesSectionsAndDisplaysWithoutMatches() throws {
    let p = try #require(placement)
    let spaces = [space(0, on: 7), space(1, on: 12), space(2, on: 12), space(3, on: 9)]
    let windows = [
      win(1, "Mail", in: 0), win(2, "Safari", in: 1), win(3, "Mail", in: 2),
      win(4, "Tern", in: 3),
    ]
    let overview = Overview(placement: p, spaces: spaces, windows: windows, query: "mail")
    try #require(overview.displays.map(\.id) == [7, 12])
    #expect(overview.displays[1].sections.map(\.id) == [ids[2]])
  }

  @Test func excludesAWindowByID() {
    let spaces = [space(0, on: 1)]
    let other = WindowSummary(id: WindowID(pid: 2, number: 1), app: "App", space: ids[0])
    let windows = [win(1, in: 0), other]
    let overview = Overview(
      placement: nil, spaces: spaces, windows: windows, query: "alpha", excluding: id(1),
      selection: id(1))
    #expect(ids(of: overview) == [other.id])
    #expect(overview.selection == other.id)
  }

  @Test func refreshDropsClosedOrFilteredSelectionAndClearsEmptyResults() {
    let spaces = [space(0, on: 1)]
    let first = win(1, "Mail", in: 0)
    let second = win(2, "Tern", in: 0)
    func refreshed(_ windows: [WindowSummary], query: String = "") -> Overview {
      Overview(placement: nil, spaces: spaces, windows: windows, query: query, selection: second.id)
    }
    #expect(refreshed([first, second]).selection == second.id)
    #expect(refreshed([first, second], query: "mail").selection == first.id)
    #expect(refreshed([first]).selection == first.id)
    for empty in [refreshed([]), refreshed([first, second], query: "zzz")] {
      #expect(empty.selection == nil)
      #expect(empty.displays.isEmpty)
    }
  }

  @Test func listsEveryStackMemberInStableOrderWhateverIsActiveOrConcealed() throws {
    var model = SpaceModel(names: ["A", "B"])
    let space = model.spaceOrder[0]
    for n in 1...3 { model.adopt(id(n), into: space) }
    model.group(id(2), with: id(1))
    model.group(id(3), with: id(1))
    func overview(active: Int, query: String = "") throws -> Overview {
      model.selectInGroup(id(active))
      let group = try #require(model.space(space)?.stackGroup(containing: id(1)))
      let windows = (1...3).map { n in
        WindowSummary(
          id: id(n), app: "App", title: "T\(n)", space: space, active: n == active,
          concealed: n != active, stack: group)
      }
      let summary = SpaceSummary(
        id: space, name: "A", screen: 1, shown: false, focused: false, layout: .stack)
      return Overview(placement: nil, spaces: [summary], windows: windows, query: query)
    }
    let expected = [id(1), id(2), id(3)]
    for active in 1...3 { #expect(ids(of: try overview(active: active)) == expected) }
    #expect(ids(of: try overview(active: 1, query: "T3")) == [id(3)])
  }
}
