import BallastCore
import Foundation
import Testing

private typealias Identity = SessionMatcher.Identity
private typealias Record = SessionMatcher.Record
private typealias Arrival = SessionMatcher.Arrival
private typealias Decision = SessionMatcher.Decision

private let spaces = Configuration.defaults.spaceOrder
private let now = Date(timeIntervalSince1970: 2_000_000)
private let mail = Data([1])
private let notes = Data([2])
private let docA = Data([3])
private let docB = Data([4])
private let winX = Data([5])
private let winY = Data([6])
private let fallback = Adoption.place(space: spaces[1], floating: true)

private func id(_ n: Int) -> UUID {
  UUID(uuidString: "00000000-0000-0000-0000-\(String(format: "%012d", n))")!
}
private func key(_ number: Int, pid: Int32 = 10, started: Double = 1000) -> WindowKey {
  WindowKey(pid: pid, started: started, number: number)
}
private func ident(
  app: Data = mail, doc: Data? = nil, win: SessionMatcher.Identity.Window? = nil
) -> Identity {
  Identity(app: app, document: doc, window: win)
}
private func record(_ n: Int, _ identity: Identity) -> Record {
  Record(id: id(n), identity: identity, space: spaces[0], floating: false, lastSeen: now)
}
private func arrival(_ number: Int, _ identity: Identity, pid: Int32 = 10, started: Double = 1000)
  -> Arrival
{
  Arrival(
    key: key(number, pid: pid, started: started), identity: identity,
    placement: .ordinary(fallback))
}
private func plan(_ records: [Record], _ arrivals: [Arrival], apps: Set<Data> = [mail, notes])
  -> SessionMatcher.Plan
{
  SessionMatcher.plan(
    records: records, arrivals: arrivals, completeApps: apps, spaces: Set(spaces), now: now)
}
private func restore(_ n: Int) -> Decision {
  .restore(record: id(n), placement: .place(space: spaces[0], floating: false))
}

/// The plan is the same whichever way round the inputs arrive.
private func expectStable(_ records: [Record], _ arrivals: [Arrival]) -> SessionMatcher.Plan {
  let saved = records
  let listed = arrivals
  let forward = plan(records, arrivals)
  #expect(plan(records.reversed(), arrivals.reversed()) == forward)
  #expect(plan(records, arrivals.reversed()) == forward)
  #expect(plan(records.reversed(), arrivals) == forward)
  #expect(records == saved)
  #expect(arrivals == listed)
  return forward
}

@Suite("Session identity matching")
struct SessionIdentityTests {
  @Test func uniqueStrongFieldsRestoreTheirOwnRecord() {
    let result = expectStable(
      [record(1, ident(doc: docA)), record(2, ident(doc: docB))],
      [arrival(1, ident(doc: docB)), arrival(2, ident(doc: docA))])
    #expect(result.decisions == [key(1): restore(2), key(2): restore(1)])
    #expect(result.claims == [id(1): key(2), id(2): key(1)])
  }

  @Test func durableWindowIDAloneMatchesAndGenericIsDiscarded() {
    let result = expectStable(
      [record(1, ident(win: .durable(winX))), record(2, ident(doc: docA, win: .generic))],
      [arrival(1, ident(win: .durable(winX))), arrival(2, ident(doc: docA, win: .generic))])
    #expect(result.decisions == [key(1): restore(1), key(2): restore(2)])
  }

  @Test func noStableIDNeverMatches() {
    let result = expectStable(
      [record(1, ident()), record(2, ident(win: .generic))],
      [arrival(1, ident()), arrival(2, ident(win: .generic))])
    #expect(result.decisions == [key(1): .adopt(fallback), key(2): .adopt(fallback)])
    #expect(result.claims.isEmpty)
  }

  @Test func documentAndWindowBytesAreSeparateDomains() {
    let result = plan([record(1, ident(doc: docA))], [arrival(1, ident(win: .durable(docA)))])
    #expect(result.decisions == [key(1): .adopt(fallback)])
    #expect(result.claims.isEmpty)
  }

  @Test func sameDocumentInAnotherAppIsADifferentIdentity() {
    let result = expectStable(
      [record(1, ident(app: mail, doc: docA)), record(2, ident(app: notes, doc: docA))],
      [arrival(1, ident(app: notes, doc: docA))])
    #expect(result.decisions == [key(1): restore(2)])
    #expect(result.claims == [id(2): key(1)])
  }

  @Test func processInstancesOfOneAppMatchByTheirOwnDocuments() {
    let result = expectStable(
      [record(1, ident(doc: docA)), record(2, ident(doc: docB))],
      [arrival(1, ident(doc: docA), pid: 10), arrival(1, ident(doc: docB), pid: 11, started: 2000)])
    #expect(
      result.decisions == [
        key(1, pid: 10): restore(1), key(1, pid: 11, started: 2000): restore(2),
      ])
  }

  @Test func instancesOpeningTheSameDocumentAreAmbiguous() {
    let result = expectStable(
      [record(1, ident(doc: docA))],
      [arrival(1, ident(doc: docA), pid: 10), arrival(1, ident(doc: docA), pid: 11, started: 2000)])
    #expect(
      result.decisions == [
        key(1, pid: 10): .adopt(fallback), key(1, pid: 11, started: 2000): .adopt(fallback),
      ])
    #expect(result.claims.isEmpty)
  }

  @Test(arguments: [true, false])
  func twoWindowsOnOneDocumentAreAmbiguousDespiteDistinctWindowIDs(onSavedSide: Bool) {
    let x = ident(doc: docA, win: .durable(winX))
    let y = ident(doc: docA, win: .durable(winY))
    let result =
      onSavedSide
      ? expectStable([record(1, x), record(2, y)], [arrival(1, x)])
      : expectStable([record(1, x)], [arrival(1, x), arrival(2, y)])
    #expect(result.decisions.values.allSatisfy { $0 == .adopt(fallback) })
    #expect(result.decisions.count == (onSavedSide ? 1 : 2))
    #expect(result.claims.isEmpty)
  }

  @Test(arguments: [true, false])
  func duplicateDurableWindowIDsAreAmbiguous(onSavedSide: Bool) {
    let x = ident(win: .durable(winX))
    let result =
      onSavedSide
      ? expectStable([record(1, x), record(2, x)], [arrival(1, x)])
      : expectStable([record(1, x)], [arrival(1, x), arrival(2, x)])
    #expect(result.decisions.values.allSatisfy { $0 == .adopt(fallback) })
    #expect(result.claims.isEmpty)
  }

  @Test func ambiguityOfOneWindowLeavesAnUnrelatedWindowMatched() {
    let result = expectStable(
      [record(1, ident(doc: docA)), record(2, ident(doc: docA)), record(3, ident(doc: docB))],
      [arrival(1, ident(doc: docA)), arrival(2, ident(doc: docB))])
    #expect(result.decisions == [key(1): .adopt(fallback), key(2): restore(3)])
    #expect(result.claims == [id(3): key(2)])
  }

  @Test func conflictingStrongFieldsDoNotMatch() {
    let result = expectStable(
      [record(1, ident(doc: docA, win: .durable(winX)))],
      [arrival(1, ident(doc: docA, win: .durable(winY)))])
    #expect(result.decisions == [key(1): .adopt(fallback)])
    #expect(result.claims.isEmpty)
  }

  @Test func crossedStrongFieldsDoNotMatchEitherRecord() {
    let result = expectStable(
      [
        record(1, ident(doc: docA, win: .durable(winX))),
        record(2, ident(doc: docB, win: .durable(winY))),
      ],
      [arrival(1, ident(doc: docA, win: .durable(winY)))])
    #expect(result.decisions == [key(1): .adopt(fallback)])
    #expect(result.claims.isEmpty)
  }

  @Test(arguments: [true, false])
  func aStrongFieldMissingOnOneSideDoesNotMatch(savedHasExtra: Bool) {
    let both = ident(doc: docA, win: .durable(winX))
    let docOnly = ident(doc: docA)
    let result =
      savedHasExtra
      ? plan([record(1, both)], [arrival(1, docOnly)])
      : plan([record(1, docOnly)], [arrival(1, both)])
    #expect(result.decisions == [key(1): .adopt(fallback)])
    #expect(result.claims.isEmpty)
  }

  @Test func anUnresolvedLiveCompetitorDefersItsAppsMatches() {
    let result = expectStable(
      [record(1, ident(doc: docA))],
      [arrival(1, ident(doc: docA)), arrival(2, ident())])
    #expect(result.decisions == [key(1): .adopt(fallback), key(2): .adopt(fallback)])
    #expect(result.claims.isEmpty)
  }

  @Test func anIncompleteAppDefersWhileACompleteAppStillRestores() {
    let result = plan(
      [record(1, ident(app: mail, doc: docA)), record(2, ident(app: notes, doc: docA))],
      [arrival(1, ident(app: mail, doc: docA)), arrival(2, ident(app: notes, doc: docA))],
      apps: [notes])
    #expect(result.decisions[key(1)] == .adopt(fallback))
    #expect(result.decisions[key(2)] == restore(2))
    #expect(result.claims == [id(2): key(2)])
  }
}

struct SessionPrecedenceTests {
  @Test func savedPlacementBeatsOrdinaryRulesButNotAnIgnoreException() {
    var config = Configuration.defaults
    config.appRules = [
      .init(bundleID: "app", space: spaces[1].rawValue, policy: .float),
      .init(
        bundleID: "app", policy: .ignore,
        match: .init(field: .identifier, comparison: .equals, value: "excluded")),
    ]
    func listed(_ n: Int, _ doc: Data, identifier: String? = nil) -> Arrival {
      let rule = config.adoption(
        of: "app", resizable: true, title: "Same title", identifier: identifier)
      return Arrival(key: key(n), identity: ident(doc: doc), placement: .ordinary(rule))
    }
    let result = expectStable(
      [record(1, ident(doc: docA)), record(2, ident(doc: docB))],
      [listed(1, docB, identifier: "excluded"), listed(2, docA), listed(3, Data([7]))])
    #expect(
      result.decisions == [
        key(1): .adopt(.attach), key(2): restore(1), key(3): .adopt(fallback),
      ])
    #expect(result.claims == [id(1): key(2)])
  }

  @Test func lateEvidenceCannotOverrideRecoveryOrUserEdits() {
    let document = ident(doc: docA)
    let records = [record(1, document)]
    let unknown = plan(records, [arrival(1, ident(win: .generic))])
    #expect(unknown.decisions == [key(1): .adopt(fallback)])
    #expect(unknown.claims.isEmpty)
    let partial = plan(records, [arrival(1, document)], apps: [])
    #expect(partial.decisions == [key(1): .adopt(fallback)])
    #expect(partial.claims.isEmpty)
    #expect(plan(records, [arrival(1, document)]).decisions == [key(1): restore(1)])
    for placement in [SessionMatcher.Placement.edited, .recovered] {
      let protected = Arrival(key: key(1), identity: document, placement: placement)
      let result = plan(records, [protected])
      #expect(result.decisions == [key(1): .preserve])
      #expect(result.claims.isEmpty)
    }
    let fixed = Arrival(
      key: key(1), identity: document, placement: .ordinary(fallback), resizable: false)
    #expect(
      plan(records, [fixed]).decisions[key(1)]
        == .restore(record: id(1), placement: .place(space: spaces[0], floating: true)))
  }

  @Test func retriesCannotReuseEitherSideOfAClaim() {
    let a = ident(doc: docA)
    let b = ident(doc: docB)
    let records = [record(1, a), record(2, b)]
    let first = plan(records, [arrival(1, a)])
    let claims = first.claims
    func retry(_ arrivals: [Arrival]) -> SessionMatcher.Plan {
      SessionMatcher.plan(
        records: records, arrivals: arrivals, completeApps: [mail], spaces: Set(spaces),
        now: now, claims: claims)
    }
    #expect(retry([]).claims == [id(1): key(1)])
    #expect(retry([arrival(1, a)]).decisions == [key(1): .preserve])
    #expect(retry([arrival(1, b)]).decisions == [key(1): .preserve])
    let replacement = arrival(1, a, started: 2000)
    let later = retry([replacement, arrival(2, b)])
    #expect(later.decisions == [replacement.key: .adopt(fallback), key(2): restore(2)])
    #expect(later.claims == [id(1): key(1), id(2): key(2)])
    #expect(claims == [id(1): key(1)])
    let reused = arrival(1, ident(), started: 2000)
    #expect(plan(records, [reused]).decisions == [reused.key: .adopt(fallback)])
  }

  @Test func freshnessAndDestinationAreCheckedOnEveryPass() {
    let identity = ident(doc: docA)
    let week: TimeInterval = 7 * 24 * 60 * 60
    func attempt(age: TimeInterval, superseded: Bool = false, available: Bool = true)
      -> SessionMatcher.Plan
    {
      let hint = Record(
        id: id(1), identity: identity, space: spaces[0], floating: true,
        lastSeen: now.addingTimeInterval(-age), superseded: superseded)
      return SessionMatcher.plan(
        records: [hint], arrivals: [arrival(1, identity)], completeApps: [mail],
        spaces: available ? Set(spaces) : [spaces[1]], now: now)
    }
    #expect(
      attempt(age: week - 1).decisions[key(1)]
        == .restore(record: id(1), placement: .place(space: spaces[0], floating: true)))
    for result in [
      attempt(age: week), attempt(age: -1), attempt(age: 0, superseded: true),
      attempt(age: 0, available: false),
    ] {
      #expect(result.decisions == [key(1): .adopt(fallback)])
      #expect(result.claims.isEmpty)
    }
  }

  @Test func aSoleWindowStillNeedsAnAppAndStableEvidence() {
    for identity in [
      ident(), ident(win: .generic), ident(doc: Data()), ident(win: .durable(Data())),
      ident(app: Data(), doc: docA),
    ] {
      let result = plan(
        [record(1, identity)], [arrival(1, identity)], apps: [identity.app])
      #expect(result.decisions == [key(1): .adopt(fallback)])
      #expect(result.claims.isEmpty)
    }
  }

  @Test func duplicateHandlesCannotClaimDifferentPairs() {
    let a = ident(doc: docA)
    let b = ident(doc: docB)
    let saved = expectStable([record(1, a), record(1, b)], [arrival(1, a), arrival(2, b)])
    #expect(saved.decisions == [key(1): .adopt(fallback), key(2): .adopt(fallback)])
    #expect(saved.claims.isEmpty)
    let live = expectStable([record(1, a), record(2, b)], [arrival(1, a), arrival(1, b)])
    #expect(live.decisions == [key(1): .preserve])
    #expect(live.claims.isEmpty)
  }
}
