import Foundation

/// Worker-owned associations between this run's windows and the ordered, private session.
/// Missing listings never release a claim. Only a confirmed close retires the document.
package struct SessionRestoration {
  private var hints: [SessionHint]
  private var live: [WindowID: SessionHint] = [:]
  private var returned: Set<WindowID> = []
  package private(set) var retired: Set<UUID> = []

  package init(hints: [SessionHint]) { self.hints = hints }

  /// Keep the binding as an anchor, but never reposition this return for a late survivor.
  package mutating func preserveOrder(of window: WindowID) {
    returned.remove(window)
  }

  package mutating func remove(_ window: WindowID, closed: Bool) {
    returned.remove(window)
    guard let hint = live.removeValue(forKey: window), closed else { return }
    retired.insert(hint.id)
  }

  package func needsEvidence(
    for arrivals: [SessionMatcher.Arrival], in model: SpaceModel, now: Date
  ) -> Bool {
    guard arrivals.contains(where: { live[$0.key.id] == nil }) else { return false }
    let bound = Set(live.values.map(\.id))
    let awaitingRank = Set(returned.compactMap(model.spaceID(containing:)))
    for hint in hints where !retired.contains(hint.id) && !bound.contains(hint.id) {
      let record = hint.record
      guard record.isFresh(at: now) else { continue }
      for arrival in arrivals where arrival.identity.app == record.identity.app {
        let id = arrival.key.id
        guard live[id] == nil, arrival.placement != .edited, arrival.placement != .ordinary(.ignore)
        else { continue }
        if case .ordinary = arrival.placement,
          arrival.key.started > hint.lastSeen.timeIntervalSince1970
        {
          return true
        }
        // Exact recovery can supply either end of an unfinished rank, never a placement.
        let pendingReturn = arrival.placement == .recovered && hint.awaitingRank == true
        if pendingReturn || awaitingRank.contains(hint.space),
          model.spaceID(containing: id) == hint.space
        {
          return true
        }
      }
    }
    return false
  }

  /// Keep the ordinary adoption until visibility commits. A refused hide must not consume
  /// the match, or leave the window assigned to a Space that isn't showing it.
  package mutating func restore(
    _ arrivals: [SessionMatcher.Arrival], completeApps: Set<Data>, now: Date,
    session: inout SpaceSession, desktop: some SpaceDesktop, isCurrent: () -> Bool = { true }
  ) -> TransitionResult? {
    let spaces = Set(session.model.spaceOrder)
    let bound = Set(live.values.map(\.id))
    let pending = hints.filter { !bound.contains($0.id) && !retired.contains($0.id) }
    for hint in pending where !spaces.contains(hint.space) || !hint.record.isFresh(at: now) {
      retired.insert(hint.id)
    }
    // Look up anchors as well as placements. Exact survivors and edited windows may
    // identify their old slot for a peer, but never take placement from that slot.
    let candidates = arrivals.map { arrival in
      switch arrival.placement {
      case .ordinary(.place): return arrival
      case .ordinary(.ignore):
        returned.remove(arrival.key.id)
        return arrival
      case .recovered, .edited:
        if arrival.placement == .edited { returned.remove(arrival.key.id) }
        return SessionMatcher.Arrival(
          key: arrival.key, identity: arrival.identity,
          placement: .ordinary(.place(space: nil, floating: false)))
      }
    }
    let plan = SessionMatcher.plan(
      records: pending.map(\.record), arrivals: candidates, completeApps: completeApps,
      spaces: spaces, now: now)
    // A failed visibility change can roll back placement, not an observed duplicate.
    retired.formUnion(plan.duplicates)
    var next = self
    let rollback = ActionRollback(model: session.model, setup: session.setup)
    guard
      next.reconcile(
        arrivals, plan: plan, pending: pending, completeApps: completeApps, now: now,
        model: &session.model)
    else {
      self = next
      return nil
    }
    let overflow = session.overflowed
    let moved = arrivals.compactMap { arrival -> WindowID? in
      let id = arrival.key.id
      return session.model.spaceID(containing: id) != rollback.model.spaceID(containing: id)
        ? id : nil
    }
    session.overflowed.subtract(moved)
    let result = session.showShown(rollback: rollback, desktop: desktop, isCurrent: isCurrent)
    guard case .success = result else {
      session.overflowed = overflow
      return result
    }
    for id in moved {
      if let old = rollback.model.spaceID(containing: id) { session.forgetLayout(id, in: old) }
    }
    self = next
    return result
  }

  private mutating func reconcile(
    _ arrivals: [SessionMatcher.Arrival], plan: SessionMatcher.Plan, pending: [SessionHint],
    completeApps: Set<Data>, now: Date, model: inout SpaceModel
  ) -> Bool {
    let byKey = Dictionary(uniqueKeysWithValues: arrivals.map { ($0.key, $0) })
    var anchors = Dictionary(uniqueKeysWithValues: live.map { ($0.value.id, $0.key) })
    var previous: [SpaceID: WindowID] = [:]
    var restored = false
    for hint in hints where !retired.contains(hint.id) {
      if let key = plan.claims[hint.id], let arrival = byKey[key], live[key.id] == nil,
        model.spaceID(containing: key.id) != nil,
        case .restore(_, let placement) = plan.decisions[key]
      {
        if case .ordinary = arrival.placement, key.started > hint.lastSeen.timeIntervalSince1970,
          key.started <= now.timeIntervalSince1970
        {
          _ = model.transfer(key.id, to: hint.space, at: nil, recency: nil)
          model.reorder(key.id, after: previous[hint.space])
          model.setFloating(key.id, placement.floating)
          returned.insert(key.id)
          restored = true
        } else if arrival.placement == .recovered, hint.awaitingRank == true,
          model.spaceID(containing: key.id) == hint.space
        {
          returned.insert(key.id)
        }
        live[key.id] = hint
        anchors[hint.id] = key.id
      }
      if let id = anchors[hint.id], model.spaceID(containing: id) == hint.space {
        previous[hint.space] = id
      }
    }
    if !returned.isEmpty, reconcileRanks(anchors, arrivals: arrivals, model: &model) {
      restored = true
    }

    let unresolved = Set(
      arrivals.compactMap { arrival in
        let identity = arrival.identity
        return identity.document == nil && identity.durableWindow == nil ? identity.app : nil
      })
    for arrival in arrivals {
      let id = arrival.key.id
      let identity = arrival.identity
      guard arrival.placement != .ordinary(.ignore),
        let space = model.spaceID(containing: id).flatMap(model.space),
        completeApps.contains(identity.app),
        identity.document != nil || identity.durableWindow != nil
      else { continue }
      var old = live[id]
      if old?.record.identity != identity {
        // An unidentified competitor can still answer for a non-duplicate hint.
        let conflicts = pending.filter { hint in
          let saved = hint.record.identity
          return !retired.contains(hint.id) && anchors[hint.id] == nil && saved.app == identity.app
            && ((saved.document != nil && saved.document == identity.document)
              || (saved.durableWindow != nil && saved.durableWindow == identity.durableWindow))
        }
        if !conflicts.isEmpty && unresolved.contains(identity.app) { continue }
        retired.formUnion(conflicts.map(\.id))
        returned.remove(id)
        if let old { retired.insert(old.id) }
        old = nil
      }
      live[id] = SessionHint(
        id: old?.id ?? UUID(), identity: identity, space: space.id,
        floating: space.floating.contains(id), lastSeen: now,
        nickname: old?.nickname, group: old?.group, width: old?.width, height: old?.height)
    }
    return restored
  }

  /// A late peer can expose an inversion on either side of a return. Walk toward
  /// each end so consecutive returns follow their neighbor without moving survivors.
  private mutating func reconcileRanks(
    _ anchors: [UUID: WindowID], arrivals: [SessionMatcher.Arrival], model: inout SpaceModel
  ) -> Bool {
    let protected = Set(
      arrivals.compactMap {
        $0.placement == .edited || $0.placement == .ordinary(.ignore) ? $0.key.id : nil
      })
    var missing: Set<SpaceID> = []
    var changed = false
    func align(_ order: some Sequence<SessionHint>, after: Bool) {
      var neighbor: [SpaceID: WindowID] = [:]
      for hint in order where !retired.contains(hint.id) {
        guard let id = anchors[hint.id] else {
          missing.insert(hint.space)
          continue
        }
        guard model.spaceID(containing: id) == hint.space else { continue }
        if returned.contains(id), let peer = neighbor[hint.space],
          let windows = model.space(hint.space)?.windows, let index = windows.firstIndex(of: peer),
          (after ? windows[..<index] : windows[index...]).contains(id)
        {
          // Removing a window before its peer shifts the peer one slot left.
          model.reorder(id, to: index)
          changed = true
        }
        neighbor[hint.space] = protected.contains(id) ? nil : id
      }
    }
    align(hints, after: true)
    align(hints.reversed(), after: false)
    returned = returned.filter { id in
      guard let space = model.spaceID(containing: id) else { return false }
      return missing.contains(space)
    }
    return changed
  }

  /// A checkpoint can reflect a move or reorder, but only discovery advances lastSeen.
  package mutating func checkpoint(_ model: SpaceModel) -> [SessionHint] {
    var verified: [SessionHint] = []
    for space in model.spaces {
      for id in space.windows {
        guard let old = live[id] else { continue }
        let floating = space.floating.contains(id)
        var hint = SessionHint(
          id: old.id, identity: old.record.identity, space: space.id, floating: floating,
          lastSeen: old.lastSeen, nickname: old.nickname, group: floating ? nil : old.group,
          width: old.width, height: old.height)
        if returned.contains(id) { hint.awaitingRank = true }
        live[id] = hint
        verified.append(hint)
      }
    }
    hints = SessionHint.merging(verified, pending: hints, closed: retired)
    return verified
  }

  package mutating func saved() { retired.removeAll() }
}
