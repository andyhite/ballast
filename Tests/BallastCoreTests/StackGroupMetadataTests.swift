import BallastCore
import Foundation
import Testing

@Suite struct StackGroupMetadataTests {
  enum Damage: CaseIterable {
    case absent, wrongType, malformedNeighbor, duplicate, overlapping, crossSpace, floating
    case staleActive, missingActive
  }

  @Test(arguments: Damage.allCases)
  func damagedGroupsNeverBlockEmergencyRestore(_ damage: Damage) throws {
    let ids = (1...5).map { WindowID(pid: 10, number: $0) }
    let hidden = ids[4]
    let home = CGRect(x: 100, y: 100, width: 600, height: 400)
    let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let screens = [ScreenArea(id: 1, frame: frame, visible: frame, primaryHeight: 800)]
    let desktop = TestDesktop(ScriptedClient([hidden: home]), screens: screens)
    var model = SpaceModel(names: ["Work", "Home"])
    let empty = model
    for id in ids.dropLast() { model.adopt(id, floating: id == ids[3]) }
    model.adopt(hidden, into: model.spaceOrder[1])
    model.group(ids[1], with: ids[0])
    var session = SpaceSession(model: model)
    _ = try session.concealer.conceal(hidden, screens: screens, client: desktop.client).get()
    #expect(session.save(to: desktop))

    let url = desktop.store.url
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    var root = try #require(json as? [String: Any])
    var spaces = try #require(root["spaces"] as? [[String: Any]])
    let keys = try #require(spaces[0]["windows"] as? [Any])
    let other = try #require((spaces[1]["windows"] as? [Any])?.first)
    let healthy = try #require((spaces[0]["stackGroups"] as? [Any])?.first)
    func group(_ a: Any, _ b: Any) -> Any { ["members": [a, b], "active": b] }
    let damaged: Any? =
      switch damage {
      case .absent: nil
      case .wrongType: 7
      case .malformedNeighbor: ["bad", [1, 2], ["members": [keys[0]]], healthy] as [Any]
      case .duplicate: [group(keys[0], keys[0])]
      case .overlapping: [healthy, group(keys[1], keys[2])]
      case .crossSpace: [group(keys[0], other)]
      case .floating: [group(keys[2], keys[3])]
      case .staleActive: [["members": [keys[0], keys[1]], "active": other]]
      case .missingActive: [["members": [keys[0], keys[1]]]]
      }
    spaces[0]["stackGroups"] = damaged
    root["spaces"] = spaces
    try JSONSerialization.data(withJSONObject: root).write(to: url)

    var saved = try desktop.store.load()
    let restored = saved.restoreHidden(
      screens: screens, started: { _ in 1 }, client: desktop.client)
    #expect(restored.map(\.id) == [hidden])
    #expect(desktop.client.frames[hidden] == home)
    var next = empty
    var recovery = Recovery(saved)
    for id in ids.reversed() {
      let key = try #require(desktop.key(id))
      #expect(recovery.place(id, key: key, in: &next))
    }
    #expect(next.spaces.map(\.windows) == model.spaces.map(\.windows))
    #expect(next.spaces.map(\.floating) == model.spaces.map(\.floating))
    let keep = damage == .malformedNeighbor || damage == .overlapping
    #expect(next.spaces.flatMap(\.stackGroups) == (keep ? model.spaces[0].stackGroups : []))
  }
}
