import Foundation

/// Optional restart hints, separate from exact WindowKey recovery and emergency reveals.
public enum SessionMatcher {
  /// Only keyed fingerprints cross this boundary. The collector must establish durability;
  /// a generic AX value carries no identity, even when only one window reports it.
  public struct Identity: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    public enum Window: Sendable {
      case generic
      case durable(Data)
    }

    public let app: Data
    public let document: Data?
    public let durableWindow: Data?

    public var description: String { "Session identity (private)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public init(app: Data, document: Data? = nil, window: Window? = nil) {
      self.app = app
      self.document = document
      if case .durable(let value) = window {
        durableWindow = value
      } else {
        durableWindow = nil
      }
    }
  }

  public struct Record: Equatable, Sendable {
    public let id: UUID
    public let identity: Identity
    public let space: SpaceID
    public let floating: Bool
    public let lastSeen: Date
    public let superseded: Bool

    package func isFresh(at now: Date) -> Bool {
      let age = now.timeIntervalSince(lastSeen)
      return age >= 0 && age < 7 * 24 * 60 * 60
    }

    public init(
      id: UUID, identity: Identity, space: SpaceID, floating: Bool, lastSeen: Date,
      superseded: Bool = false
    ) {
      self.id = id
      self.identity = identity
      self.space = space
      self.floating = floating
      self.lastSeen = lastSeen
      self.superseded = superseded
    }
  }

  public enum Placement: Equatable, Sendable {
    case ordinary(Adoption)
    case recovered
    /// Any intervening user change, including a property edit, wins over a delayed match.
    case edited
  }

  public struct Arrival: Equatable, Sendable {
    public let key: WindowKey
    public let identity: Identity
    public let placement: Placement
    public let resizable: Bool

    public init(
      key: WindowKey, identity: Identity, placement: Placement, resizable: Bool = true
    ) {
      self.key = key
      self.identity = identity
      self.placement = placement
      self.resizable = resizable
    }
  }

  public enum Decision: Equatable, Sendable {
    case preserve
    case adopt(Adoption)
    case restore(record: UUID, placement: Adoption)
  }

  public struct Plan: Equatable, Sendable {
    public let decisions: [WindowKey: Decision]
    /// Carry forward even when the claimed window drops out of the next listing.
    public let claims: [UUID: WindowKey]
    /// Two known competitors rule out a saved placement even if other windows are unresolved.
    let duplicates: Set<UUID>
  }

  /// Include all instances of an app in one pass. Only mark it complete if none of its
  /// listings are partial. A WindowKey addresses a decision; it never proves a restart match.
  public static func plan(
    records: [Record], arrivals: [Arrival], completeApps: Set<Data>, spaces: Set<SpaceID>,
    now: Date, claims: [UUID: WindowKey] = [:]
  ) -> Plan {
    // Count competitors before resolving anything. Removing a match must never break a tie.
    var live = Index<WindowKey>()
    for arrival in arrivals { live.add(arrival.key, arrival.identity) }
    var duplicates: Set<UUID> = []
    var saved = Index<UUID>()
    var hints: [Identity: Record] = [:]
    for record in records {
      guard !record.superseded, claims[record.id] == nil, spaces.contains(record.space),
        record.isFresh(at: now)
      else { continue }
      if live.duplicated(record.identity) { duplicates.insert(record.id) }
      saved.add(record.id, record.identity)
      hints[record.identity] = record
    }

    let taken = Set(claims.values)
    var next = claims
    var decisions: [WindowKey: Decision] = [:]
    for arrival in arrivals {
      let key = arrival.key
      guard case .ordinary(let rule) = arrival.placement, !taken.contains(key), live.ids[key] == 1
      else {
        decisions[key] = .preserve
        continue
      }
      let identity = arrival.identity
      guard rule != .ignore, completeApps.contains(identity.app),
        let record = hints[identity], saved.ids[record.id] == 1,
        saved.unique(identity), live.unique(identity)
      else {
        decisions[key] = .adopt(rule)
        continue
      }
      let placement = Adoption.place(
        space: record.space, floating: record.floating || !arrival.resizable)
      decisions[key] = .restore(record: record.id, placement: placement)
      next[record.id] = key
    }
    return Plan(decisions: decisions, claims: next, duplicates: duplicates)
  }

  /// Equality requires all strong fields to agree. Count them separately as well: two
  /// windows on one document are ambiguous even if their durable identifiers differ.
  private struct Index<ID: Hashable> {
    var ids: [ID: Int] = [:]
    var documents: [Data: [Data: Int]] = [:]
    var windows: [Data: [Data: Int]] = [:]
    var unresolved: Set<Data> = []

    mutating func add(_ id: ID, _ identity: Identity) {
      ids[id, default: 0] += 1
      let app = identity.app
      if let document = identity.document {
        documents[app, default: [:]][document, default: 0] += 1
      }
      if let window = identity.durableWindow {
        windows[app, default: [:]][window, default: 0] += 1
      }
      if (identity.document == nil && identity.durableWindow == nil)
        || identity.document?.isEmpty == true || identity.durableWindow?.isEmpty == true
      {
        unresolved.insert(app)
      }
    }

    func unique(_ identity: Identity) -> Bool {
      !identity.app.isEmpty && !unresolved.contains(identity.app) && !duplicated(identity)
    }

    func duplicated(_ identity: Identity) -> Bool {
      let app = identity.app
      if let document = identity.document, (documents[app]?[document] ?? 0) > 1 { return true }
      if let window = identity.durableWindow, (windows[app]?[window] ?? 0) > 1 { return true }
      return false
    }
  }
}
