import Foundation

/// The restart allowlist. Array order within a Space is its saved window order.
package struct SessionHint: Codable, Equatable, Sendable, CustomStringConvertible, CustomReflectable
{
  package static let windowLimit = 256

  package struct Group: Codable, Equatable, Sendable {
    package let id: UUID
    package let rank: Int
    package let selected: Bool

    package init(id: UUID, rank: Int, selected: Bool) {
      self.id = id
      self.rank = rank
      self.selected = selected
    }
  }

  package let id: UUID
  private let app: Data
  private let document: Data?
  private let durableWindow: Data?
  private let spaceID: UInt64
  package let floating: Bool
  package let lastSeen: Date
  package let nickname: String?
  package var group: Group?
  /// Preferred fractions of usable work area, not the last applied dimensions.
  package let width: Double?
  package let height: Double?
  /// An unedited return still has an unidentified peer in this Space.
  var awaitingRank: Bool?
  /// An exact survivor can complete this interrupted group with a later return.
  var awaitingGroup: Bool?

  package var description: String { "Session hint (private)" }
  package var customMirror: Mirror { Mirror(self, children: [:]) }

  /// Pass the time of the positive observation, never the time of a retry or save.
  package init(
    id: UUID, identity: SessionMatcher.Identity, space: SpaceID, floating: Bool, lastSeen: Date,
    nickname: String? = nil, group: Group? = nil, width: Double? = nil, height: Double? = nil
  ) {
    self.id = id
    app = identity.app
    document = identity.document
    durableWindow = identity.durableWindow
    spaceID = space.rawValue
    self.floating = floating
    self.lastSeen = lastSeen
    self.nickname = nickname
    self.group = group
    self.width = width
    self.height = height
  }

  package var space: SpaceID { SpaceID(rawValue: spaceID) }

  package var record: SessionMatcher.Record {
    let identity = SessionMatcher.Identity(
      app: app, document: document,
      window: durableWindow.map(SessionMatcher.Identity.Window.durable))
    return .init(id: id, identity: identity, space: space, floating: floating, lastSeen: lastSeen)
  }

  package func isValid(limit: Int) -> Bool {
    func validShare(_ share: Double?) -> Bool {
      guard let share else { return true }
      return share > 0 && share <= 1
    }
    if let group, floating || !(0..<limit).contains(group.rank) { return false }
    return app.count == 32 && (document != nil || durableWindow != nil)
      && (document == nil || document?.count == 32)
      && (durableWindow == nil || durableWindow?.count == 32)
      && (nickname?.utf8.count ?? 0) <= 4096 && validShare(width) && validShare(height)
  }

  /// A missing member follows its nearest surviving predecessor in the same Space.
  /// A returned member that moved is not an anchor in its old Space.
  package static func merging(_ live: [Self], pending: [Self], closed: Set<UUID>) -> [Self] {
    var current: [UUID: SpaceID] = [:]
    var selected: Set<UUID> = []
    for hint in live where current[hint.id] == nil {
      current[hint.id] = hint.space
      if let group = hint.group, group.selected { selected.insert(group.id) }
    }
    var predecessor: [SpaceID: UUID] = [:]
    var after: [UUID?: [Self]] = [:]
    for var hint in pending where !closed.contains(hint.id) {
      if let space = current[hint.id] {
        if space == hint.space { predecessor[space] = hint.id }
      } else {
        // A newer selection supersedes the missing member without renewing its evidence.
        if let group = hint.group, group.selected, selected.contains(group.id) {
          hint.group = Group(id: group.id, rank: group.rank, selected: false)
        }
        after[predecessor[hint.space], default: []].append(hint)
      }
    }
    var result = after[nil] ?? []
    for hint in live where !closed.contains(hint.id) {
      guard current.removeValue(forKey: hint.id) != nil else { continue }
      result.append(hint)
      if let waiting = after[hint.id] { result += waiting }
    }
    // Evict by age without changing Space order or dropping a live window.
    if result.count > windowLimit {
      let liveIDs = Set(live.map(\.id))
      let oldest = result.indices.filter { !liveIDs.contains(result[$0].id) }
        .sorted { result[$0].lastSeen < result[$1].lastSeen }
        .prefix(result.count - windowLimit)
      let evicted = Set(oldest.map { result[$0].id })
      result.removeAll { evicted.contains($0.id) }
    }
    return result
  }
}
