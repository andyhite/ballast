import Foundation

/// Worker-owned associations between this run's windows and the ordered, private session.
/// Missing listings never release a claim. A close or edit can supersede a pending hint.
package struct SessionRestoration {
  private var hints: [SessionHint]
  private var live: [WindowID: SessionHint] = [:]
  private var deferred: [WindowID: SessionMatcher.Identity] = [:]
  private var returned: Set<WindowID> = []
  private var stationaryMembers: Set<WindowID> = []
  private var fragmentSelections: [[WindowID]: WindowID] = [:]
  package private(set) var retired: Set<UUID> = []

  private struct Closes {
    let started: Double
    var deadlines: [UUID: Date] = [:]
  }
  private var closing: [Int32: Closes] = [:]

  package init(hints: [SessionHint]) { self.hints = hints }

  /// Keep the binding as an anchor, but never reposition this return for a late survivor.
  package mutating func preserveOrder(of window: WindowID) {
    returned.remove(window)
  }

  /// Positive evidence can veto a stale placement without proving a one-to-one match.
  package mutating func supersedeDeferred(for window: WindowID) {
    let ids = takeDeferred(for: window)
    retired.formUnion(ids)
  }

  private mutating func takeDeferred(for window: WindowID) -> Set<UUID> {
    guard let identity = deferred.removeValue(forKey: window),
      identity != live[window]?.record.identity
    else { return [] }
    var ids: Set<UUID> = []
    for pending in hints where pending.record.identity == identity {
      if !live.values.contains(where: { $0.id == pending.id }) { ids.insert(pending.id) }
    }
    return ids
  }

  package mutating func remove(_ window: WindowID, closingProcess: Double?, now: Date) {
    returned.remove(window)
    stationaryMembers.remove(window)
    defer { live[window] = nil }
    guard let started = closingProcess else {
      deferred[window] = nil
      return
    }
    var ids = takeDeferred(for: window)
    if let hint = live[window] { ids.insert(hint.id) }
    guard !ids.isEmpty else { return }
    if closing[window.pid]?.started != started { closing[window.pid] = Closes(started: started) }
    // Windows can disappear several sweeps before the process exits on quit.
    let deadline = now.addingTimeInterval(15)
    for id in ids { closing[window.pid]?.deadlines[id] = deadline }
  }

  package mutating func terminated(_ pid: Int32) {
    closing[pid] = nil
  }

  private func isClosing(_ id: UUID, in key: WindowKey) -> Bool {
    guard let closes = closing[key.pid], closes.started == key.started else { return false }
    return closes.deadlines[id] != nil
  }

  package mutating func tick(now: Date, runningStart: (Int32) -> Double?) {
    for (pid, closes) in closing {
      guard runningStart(pid) == closes.started else {
        closing[pid] = nil
        continue
      }
      for (id, deadline) in closes.deadlines where now >= deadline {
        closing[pid]?.deadlines[id] = nil
        if !live.values.contains(where: { $0.id == id }) { retired.insert(id) }
      }
      if closing[pid]?.deadlines.isEmpty == true { closing[pid] = nil }
    }
  }

  private static let renewal: TimeInterval = 3600

  /// Unrelated changes must not postpone renewal. An overdue hint that couldn't be
  /// verified this pass waits for new evidence rather than forcing a poll.
  package func nextRefresh(after now: Date) -> Date {
    var next = now.addingTimeInterval(Self.renewal)
    for hint in live.values {
      let due = hint.lastSeen.addingTimeInterval(Self.renewal)
      if due > now && due < next { next = due }
    }
    return next
  }

  package func needsEvidence(
    for arrivals: [SessionMatcher.Arrival], firstSeen: [WindowID: Date], in model: SpaceModel,
    now: Date
  ) -> Bool {
    // A window without a document can also hold up an identified peer in the same app.
    func waiting(_ arrival: SessionMatcher.Arrival) -> Bool {
      let id = arrival.key.id
      guard live[id] == nil, let start = firstSeen[id],
        arrival.placement != .edited, arrival.placement != .ordinary(.attach)
      else { return false }
      return now.timeIntervalSince(start) < 30
    }
    guard arrivals.contains(where: waiting) else { return false }
    let bound = Set(live.values.map(\.id))
    let awaitingRank = Set(returned.compactMap(model.spaceID(containing:)))
    for hint in hints where !retired.contains(hint.id) && !bound.contains(hint.id) {
      let record = hint.record
      guard record.isFresh(at: now) else { continue }
      for arrival in arrivals where arrival.identity.app == record.identity.app {
        let id = arrival.key.id
        guard waiting(arrival) else { continue }
        if isClosing(hint.id, in: arrival.key) { return true }
        if case .ordinary = arrival.placement,
          arrival.key.started > hint.lastSeen.timeIntervalSince1970
        {
          return true
        }
        // Exact recovery can supply either end of an unfinished rank, never a placement.
        let pendingReturn =
          arrival.placement == .recovered
          && (hint.awaitingRank == true || hint.awaitingGroup == true)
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
    _ arrivals: [SessionMatcher.Arrival], completeApps: Set<Data>, verifiedApps: Set<Data>? = nil,
    firstSeen: [WindowID: Date] = [:], now: Date,
    session: inout SpaceSession, desktop: some SpaceDesktop,
    rename: ((WindowID, String) -> Void)? = nil, isCurrent: () -> Bool = { true }
  ) -> TransitionResult? {
    let byKey = Dictionary(
      arrivals.lazy.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    let arrivals = byKey.count == arrivals.count ? arrivals : Array(byKey.values)
    let spaces = Set(session.model.spaceOrder)
    let bound = Set(live.values.map(\.id))
    let pending = hints.filter { !bound.contains($0.id) && !retired.contains($0.id) }
    for hint in pending where !spaces.contains(hint.space) || !hint.record.isFresh(at: now) {
      retired.insert(hint.id)
    }
    // Look up anchors as well as placements. Exact survivors and edited windows may
    // identify their old slot for a peer, but never take placement from that slot.
    let candidates = arrivals.map { arrival in
      // A close or edit may precede the next complete sweep.
      let id = arrival.key.id
      if !pending.isEmpty, arrival.placement != .ordinary(.attach),
        arrival.identity.document != nil || arrival.identity.durableWindow != nil
      {
        deferred[id] = live[id]?.record.identity == arrival.identity ? nil : arrival.identity
      }
      switch arrival.placement {
      case .ordinary(.place): return arrival
      case .ordinary(.attach):
        returned.remove(arrival.key.id)
        return arrival
      case .recovered, .edited:
        if arrival.placement == .edited { returned.remove(arrival.key.id) }
        return SessionMatcher.Arrival(
          key: arrival.key, identity: arrival.identity,
          placement: .ordinary(.place(space: nil, floating: false)))
      }
    }
    // Recheck earlier members too: a new competitor or Ignore rule can veto a late join.
    let plan = SessionMatcher.plan(
      records: hints.compactMap { retired.contains($0.id) ? nil : $0.record },
      arrivals: candidates, completeApps: completeApps,
      spaces: spaces, now: now)
    // A failed visibility change can roll back placement, not an observed duplicate.
    retired.formUnion(plan.duplicates.subtracting(bound))
    // Evidence can arrive after the edit. Keep confident slots as anchors for peers.
    for arrival in arrivals where arrival.placement == .edited {
      if case .restore = plan.decisions[arrival.key] { continue }
      supersedeDeferred(for: arrival.key.id)
    }
    var next = self
    var rollback = ActionRollback(model: session.model, setup: session.setup)
    var matches: [WindowID: Match] = [:]
    let changed = next.reconcile(
      arrivals, byKey: byKey, plan: plan, pending: pending,
      verifiedApps: verifiedApps ?? completeApps, firstSeen: firstSeen, now: now,
      model: &session.model, matches: &matches, carried: desktop.carried)
    func applyNicknames() {
      for (id, match) in matches {
        if let nickname = match.hint.nickname { rename?(id, nickname) }
      }
    }
    guard changed else {
      if !matches.isEmpty, isCurrent() { applyNicknames() }
      self = next
      return nil
    }
    rollback.anchors = session.anchors
    for (id, match) in matches where match.place {
      let hint = match.hint
      guard hint.width != nil || hint.height != nil else { continue }
      session.anchors[id] = WindowAnchor(
        width: hint.width.map { CGFloat($0) }, height: hint.height.map { CGFloat($0) })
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
      for arrival in arrivals where arrival.placement == .edited {
        supersedeDeferred(for: arrival.key.id)
      }
      return result
    }
    for id in moved {
      if let old = rollback.model.spaceID(containing: id) { session.forgetLayout(id, in: old) }
    }
    applyNicknames()
    self = next
    return result
  }

  private struct Match {
    let hint: SessionHint
    let place: Bool
  }

  private mutating func reconcile(
    _ arrivals: [SessionMatcher.Arrival], byKey: [WindowKey: SessionMatcher.Arrival],
    plan: SessionMatcher.Plan, pending: [SessionHint],
    verifiedApps: Set<Data>, firstSeen: [WindowID: Date], now: Date, model: inout SpaceModel,
    matches: inout [WindowID: Match], carried: Recovery
  ) -> Bool {
    var anchors = Dictionary(
      live.lazy.map { ($0.value.id, $0.key) }, uniquingKeysWith: { first, _ in first })
    var previous: [SpaceID: WindowID] = [:]
    var links: [WindowID] = []
    var restored = false
    for hint in hints where !retired.contains(hint.id) {
      if anchors[hint.id] == nil, let key = plan.claims[hint.id], let arrival = byKey[key],
        live[key.id] == nil, !isClosing(hint.id, in: key),
        model.spaceID(containing: key.id) != nil,
        case .restore(_, let placement) = plan.decisions[key]
      {
        if case .ordinary = arrival.placement, key.started > hint.lastSeen.timeIntervalSince1970,
          key.started <= now.timeIntervalSince1970
        {
          // A late identity still binds the slot, but must not displace a working window.
          let place = now.timeIntervalSince(firstSeen[key.id] ?? now) <= 10 * 60
          matches[key.id] = Match(hint: hint, place: place)
          if place {
            _ = model.transfer(key.id, to: hint.space, at: nil, recency: nil)
            model.reorder(key.id, after: previous[hint.space])
            model.setFloating(key.id, placement.floating)
            returned.insert(key.id)
            restored = true
          } else if hint.group != nil {
            stationaryMembers.insert(key.id)
          }
          if hint.group != nil { links.append(key.id) }
        } else if arrival.placement == .recovered,
          model.spaceID(containing: key.id) == hint.space
        {
          if hint.awaitingRank == true { returned.insert(key.id) }
          if hint.awaitingGroup == true { links.append(key.id) }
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
    for id in links { model.linkSessionMember(id) }

    let unresolved = Set(
      arrivals.compactMap { arrival in
        let identity = arrival.identity
        return identity.document == nil && identity.durableWindow == nil ? identity.app : nil
      })
    // Renew together, but never let a missing or unresolved window force repeated writes.
    let renew = arrivals.contains { arrival in
      guard arrival.placement != .ordinary(.attach), verifiedApps.contains(arrival.identity.app),
        let old = live[arrival.key.id], now.timeIntervalSince(old.lastSeen) >= Self.renewal
      else { return false }
      return old.record.identity == arrival.identity
    }
    for arrival in arrivals {
      let id = arrival.key.id
      let identity = arrival.identity
      guard arrival.placement != .ordinary(.attach),
        let space = model.spaceID(containing: id).flatMap(model.space),
        verifiedApps.contains(identity.app),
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
        // A quick reopen gets a fresh entry only after the old close is confirmed.
        if conflicts.contains(where: { isClosing($0.id, in: arrival.key) }) { continue }
        retired.formUnion(conflicts.map(\.id))
        returned.remove(id)
        stationaryMembers.remove(id)
        if let old { retired.insert(old.id) }
        old = nil
      }
      live[id] = SessionHint(
        id: old?.id ?? UUID(), identity: identity, space: space.id,
        floating: space.floating.contains(id), lastSeen: renew ? now : old?.lastSeen ?? now,
        group: old?.group)
    }
    if restoreGroups(in: &model, claims: plan.claims, carried: carried) { restored = true }
    return restored
  }

  /// A late peer can expose an inversion on either side of a return. Walk toward
  /// each end so consecutive returns follow their neighbor without moving survivors.
  private mutating func reconcileRanks(
    _ anchors: [UUID: WindowID], arrivals: [SessionMatcher.Arrival], model: inout SpaceModel
  ) -> Bool {
    let protected = Set(
      arrivals.compactMap {
        $0.placement == .edited || $0.placement == .ordinary(.attach) ? $0.key.id : nil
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
          let space = model.space(hint.space), let index = space.windows.firstIndex(of: peer),
          (after ? space.windows[..<index] : space.windows[index...]).contains(id)
        {
          if let group = space.stackGroup(containing: id) {
            if !group.members.contains(peer) {
              let first = space.stackGroup(containing: peer)?.members.first ?? peer
              guard let start = space.windows.firstIndex(of: first) else { continue }
              let anchor = start == 0 ? nil : space.windows[start - 1]
              model.reorderTile(id, after: after ? peer : anchor)
              changed = true
            }
          } else if !space.restoringStack.values.contains(id) {
            // Reordering a lone exact match would retire its link to pending siblings.
            let linked = space.sessionStackMembers.contains(id)
            model.reorder(id, to: index)
            if linked { model.linkSessionMember(id) }
            changed = true
          }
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

  private mutating func restoreGroups(
    in model: inout SpaceModel, claims: [UUID: WindowKey], carried: Recovery
  ) -> Bool {
    var changed = false
    for space in model.spaces where !space.sessionStackMembers.isEmpty {
      var pending: Set<WindowID> = []
      for saved in carried.leftover.spaces where saved.id == space.id.rawValue {
        for stack in saved.stackGroups {
          for key in stack.members {
            if let member = space.restoringStack[key] { pending.insert(member) }
          }
        }
      }
      var groups: [UUID: [(window: WindowID, group: SessionHint.Group)]] = [:]
      for id in space.sessionStackMembers {
        guard let hint = live[id], hint.space == space.id, claims[hint.id]?.id == id,
          let group = hint.group
        else { continue }
        groups[group.id, default: []].append((id, group))
      }
      for entries in groups.values where entries.count > 1 {
        let ordered = entries.sorted { $0.group.rank < $1.group.rank }
        let members = ordered.map(\.window)
        // Let the exact run assemble before inserting an optional sibling into it.
        guard pending.isDisjoint(with: members) else { continue }
        let edited = space.stackGroups.first {
          members.contains($0.active) && selectionChanged(in: $0)
        }
        let selected = edited?.active ?? ordered.first { $0.group.selected }?.window
        // Keep the link pending if assembling the stack would move or hide a late match.
        if !stationaryMembers.isDisjoint(with: members) {
          guard let active = selected ?? members.first,
            members.allSatisfy({ $0 == active || !stationaryMembers.contains($0) }),
            space.windows.contains(members)
          else { continue }
          returned.subtract(members)
        }
        if model.restoreSessionStack(members, selected: selected) { changed = true }
      }
    }
    return changed
  }

  /// Recovery can give each fragment its own active member. Only a change within
  /// the same run supersedes the saved selection for the entire group.
  private func selectionChanged(in stack: StackGroup) -> Bool {
    guard let previous = fragmentSelections[stack.members] else { return false }
    return stack.active != previous
  }

  /// A fallback for an absent selection is temporary. Preserve holes in the saved ranks
  /// until the siblings arrive; a newly composed group starts its own sequence.
  private func snapshotGroups(
    in space: Space, waiting: Set<UUID>, fragments: inout [[WindowID]: WindowID]
  ) -> [WindowID: SessionHint.Group] {
    var result: [WindowID: SessionHint.Group] = [:]
    var choices: [UUID: WindowID] = [:]
    for stack in space.stackGroups {
      let members = stack.members.filter { live[$0] != nil }
      guard !members.isEmpty else { continue }
      let old = members.compactMap { live[$0]?.group }
      let continuing =
        old.count == members.count && old.allSatisfy { $0.id == old[0].id }
        && zip(old, old.dropFirst()).allSatisfy { $0.rank < $1.rank }
      let id = continuing ? old[0].id : UUID()
      if continuing, waiting.contains(id), space.sessionStackMembers.contains(stack.active) {
        fragments[stack.members] = stack.active
        if selectionChanged(in: stack) { choices[id] = stack.active }
        continue
      }
      for (index, member) in members.enumerated() {
        result[member] = .init(
          id: id, rank: continuing ? old[index].rank : index,
          selected: member == stack.active)
      }
    }
    for member in space.sessionStackMembers where result[member] == nil {
      guard let group = live[member]?.group, waiting.contains(group.id) else { continue }
      if let choice = choices[group.id] {
        result[member] = .init(id: group.id, rank: group.rank, selected: member == choice)
      } else {
        result[member] = group
      }
    }
    return result
  }

  package func nicknamesMatch(_ tracker: some WindowTracking) -> Bool {
    live.allSatisfy { tracker.name(of: $0.key)?.nickname == $0.value.nickname }
  }

  /// A checkpoint can reflect a move or reorder, but only discovery advances lastSeen.
  package mutating func checkpoint(
    _ session: SpaceSession, nickname: (WindowID) -> String?
  ) -> [SessionHint] {
    let bound = Set(live.values.map(\.id))
    var waiting: Set<UUID> = []
    for hint in hints where !bound.contains(hint.id) && !retired.contains(hint.id) {
      guard let group = hint.group else { continue }
      waiting.insert(group.id)
    }
    var verified: [SessionHint] = []
    var fragments: [[WindowID]: WindowID] = [:]
    for space in session.model.spaces {
      // A listed peer may still be waiting for another app's complete identity sweep.
      var counts: [UUID: Int] = [:]
      for id in space.sessionStackMembers {
        if let group = live[id]?.group { counts[group.id, default: 0] += 1 }
      }
      for id in space.sessionStackMembers {
        guard let group = live[id]?.group, let count = counts[group.id], count > 1 else { continue }
        if count > (space.stackGroup(containing: id)?.members.count ?? 1) {
          waiting.insert(group.id)
        }
      }
      let groups = snapshotGroups(in: space, waiting: waiting, fragments: &fragments)
      for id in space.windows {
        guard let old = live[id] else { continue }
        let floating = space.floating.contains(id)
        let group = groups[id]
        let label = nickname(id)
        let anchor = session.anchors[id]
        var hint = SessionHint(
          id: old.id, identity: old.record.identity, space: space.id, floating: floating,
          lastSeen: old.lastSeen, nickname: (label?.utf8.count ?? 0) <= 4096 ? label : nil,
          group: group, width: anchor?.width.map { Double($0) },
          height: anchor?.height.map { Double($0) })
        if let group, waiting.contains(group.id) { hint.awaitingGroup = true }
        if returned.contains(id) { hint.awaitingRank = true }
        live[id] = hint
        verified.append(hint)
      }
    }
    fragmentSelections = fragments
    hints = SessionHint.merging(verified, pending: hints, closed: retired)
    return verified
  }

  package mutating func saved() { retired.removeAll() }
}
