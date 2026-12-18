import BallastCore
import Foundation

/// Lives on the observer worker. Only the store's generation crosses threads.
final class SessionDiscovery {
  let store: SessionStore
  private var generation: UUID?
  private var restoration = SessionRestoration(hints: [])
  private var placements: [WindowID: SessionMatcher.Placement] = [:]
  private var fixed: Set<WindowID> = []
  private var saved: [SessionHint] = []
  private var checkpointed: (spaces: [Space], anchors: [WindowID: WindowAnchor])?
  private var refresh = Date.distantPast
  private var titleChanges: Set<String> = []
  private var evidence = Batch(identities: [:], completeApps: [])
  private var refusal: TransitionRefusal?
  private var firstSeen: [WindowID: Date] = [:]

  init(store: SessionStore) { self.store = store }

  func reset() {
    generation = nil
    restoration = SessionRestoration(hints: [])
    placements.removeAll()
    fixed.removeAll()
    saved.removeAll()
    checkpointed = nil
    refresh = .distantPast
    titleChanges.removeAll()
    evidence = Batch(identities: [:], completeApps: [])
    refusal = nil
    firstSeen.removeAll()
  }

  func changed() { refresh = .distantPast }

  func titleChanged(in bundle: String?) {
    guard let bundle, generation != nil else { return }
    titleChanges.insert(bundle)
  }

  func tick(runningStart: (Int32) -> Double?) {
    guard store.trackingGeneration != nil else { return }
    restoration.tick(now: store.now, runningStart: runningStart)
  }

  func terminated(_ pid: Int32) {
    restoration.terminated(pid)
  }

  /// Capture priority before Recovery consumes any exact membership or emergency record.
  func discover(
    _ delta: WindowDelta, decisions: [WindowID: Adoption], fixed: Set<WindowID>,
    recovery: Recovery, key: (WindowID) -> WindowKey?, closingProcess: Double?
  ) {
    for id in delta.removed { titles.cancel(id) }
    for id in delta.added where titles.contains(id) {
      if let key = key(id),
        recovery.leftover.spaces.contains(where: { $0.windows.contains(key) })
          || recovery.leftover.hidden.contains(where: { $0.window == key })
      {
        titles.cancel(id)
      }
    }
    guard store.trackingGeneration != nil else { return }
    if !delta.isEmpty { changed() }
    for id in delta.removed {
      checkpointed = nil
      placements[id] = nil
      self.fixed.remove(id)
      firstSeen[id] = nil
      restoration.remove(id, closingProcess: closingProcess, now: store.now)
    }
    for id in delta.added {
      firstSeen[id] = store.now
      guard let key = key(id), let decision = decisions[id] else { continue }
      let exact =
        recovery.leftover.spaces.contains { $0.windows.contains(key) }
        || recovery.leftover.hidden.contains { $0.window == key }
      placements[id] = exact ? .recovered : .ordinary(decision)
      if fixed.contains(id) { self.fixed.insert(id) }
    }
    for id in delta.detached.keys { edited(id) }
  }

  func edited(_ id: WindowID) {
    titles.cancel(id)
    guard placements[id] != nil else { return }
    placements[id] = .edited
    checkpointed = nil
    restoration.preserveOrder(of: id)
    restoration.supersedeDeferred(for: id)
    changed()
  }

  var titles = FirstTitleRules()

  func titleChanged(_ id: WindowID, title: String, model: inout SpaceModel) -> Bool {
    guard let decision = titles.changed(id, title: title, model: &model) else { return false }
    if placements[id] != nil { placements[id] = .ordinary(decision) }
    return true
  }

  /// Even a drag within the same Space overrides the opening rule.
  func moveAttached(_ id: WindowID, to target: SpaceID, model: inout SpaceModel) -> Bool {
    titles.cancel(id)
    return model.move(id, to: target)
  }

  /// Compare's exit pass can restore pending documents, so record the committed edit first.
  func finishAction(
    _ action: WindowAction, from before: SpaceModel, to after: SpaceModel,
    finishComparison: () throws -> Void
  ) rethrows {
    edited(from: before, to: after, action: action)
    try finishComparison()
  }

  /// Only compare committed user actions, not list additions, tiling or focus history.
  func edited(from before: SpaceModel, to after: SpaceModel, action: WindowAction? = nil) {
    guard !placements.isEmpty || !titles.isEmpty else { return }
    for space in before.spaces {
      let current = after.space(space.id)
      guard
        current?.windows != space.windows || current?.floating != space.floating
          || current?.stackGroups != space.stackGroups
      else {
        continue
      }
      // An adjacent reorder and a swap have identical orders but different authors.
      switch action {
      case .reorder(let source, _):
        if space.windows.contains(source) { edited(source) }
        continue
      case .groupWindow(let source, let target):
        if space.windows.contains(source) {
          edited(source)
          edited(target)
        }
        continue
      default: break
      }
      for (index, id) in space.windows.enumerated()
      where placements[id] != nil || titles.contains(id) {
        if after.spaceID(containing: id) != space.id {
          edited(id)
          continue
        }
        switch action {
        case .drop: continue
        case .swap, .exchange, .swapMain, nil:
          if current?.windows.count == space.windows.count, current?.windows[index] != id,
            (space.stackGroup(containing: id)?.active ?? id) == id
          {
            edited(id)
            continue
          }
          if action != nil { continue }
        default: break
        }
        if current?.floating.contains(id) != space.floating.contains(id)
          || current?.stackGroup(containing: id) != space.stackGroup(containing: id)
        {
          edited(id)
        }
      }
    }
  }

  struct Batch {
    var identities: [WindowKey: SessionMatcher.Identity]
    var completeApps: Set<Data>
    var ignored: Set<WindowID> = []

    // A title-only pass has the same listing. Keep other apps' claims for cross-app stacks.
    mutating func updateTitles(_ batch: Batch) {
      for (key, identity) in batch.identities {
        identities[key] = identity
        completeApps.remove(identity.app)
      }
      completeApps.formUnion(batch.completeApps)
      ignored = batch.ignored
    }
  }

  func reconcile(
    session: inout SpaceSession, desktop: some SpaceDesktop,
    rename: @escaping (WindowID, String) -> Void, collect: (Set<String>?) -> Batch?
  ) -> TransitionResult? {
    guard let token = store.generation else {
      if let generation, generation != store.trackingGeneration { reset() }
      return nil
    }
    if token != generation {
      if generation != nil { reset() }
      let hints = store.load(token)
      guard token == store.generation else { return nil }
      restoration = SessionRestoration(hints: hints)
      generation = token
    }
    let full = store.now >= refresh
    guard full || (refusal == nil && !titleChanges.isEmpty),
      let batch = collect(full ? nil : titleChanges), store.generation == token
    else { return nil }
    titleChanges.removeAll(keepingCapacity: true)
    if full {
      evidence = batch
    } else {
      evidence.updateTitles(batch)
    }
    let now = store.now
    checkpointed = nil
    // Ignore can change while a tracked window is absent from the evidence batch.
    for id in evidence.ignored { restoration.preserveOrder(of: id) }
    let arrivals = evidence.identities.map { key, identity in
      SessionMatcher.Arrival(
        key: key, identity: identity,
        placement: batch.ignored.contains(key.id)
          ? .ordinary(.attach) : placements[key.id] ?? .edited,
        resizable: !fixed.contains(key.id))
    }
    guard store.generation == token else { return nil }
    let result = restoration.restore(
      arrivals, completeApps: evidence.completeApps, verifiedApps: batch.completeApps,
      firstSeen: firstSeen, now: now, session: &session, desktop: desktop,
      rename: rename, isCurrent: { store.generation == token })
    guard store.generation == token else {
      reset()
      return result
    }
    if case .failure(let reason) = result {
      refresh = store.now.addingTimeInterval(30)
      guard refusal != reason else { return nil }
      refusal = reason
    } else {
      refusal = nil
      let next = restoration.nextRefresh(after: now)
      refresh = full ? next : min(refresh, next)
      if restoration.needsEvidence(for: arrivals, firstSeen: firstSeen, in: session.model, now: now)
      {
        refresh = .distantPast
      }
    }
    return result
  }

  func checkpoint(_ session: SpaceSession, tracker: some WindowTracking) {
    guard let generation else { return }
    guard store.generation == generation else {
      if store.trackingGeneration != generation { reset() }
      return
    }
    let spaces = session.model.spaces
    if let checkpointed, restoration.retired.isEmpty, checkpointed.spaces == spaces,
      checkpointed.anchors == session.anchors, restoration.nicknamesMatch(tracker)
    {
      return
    }
    checkpointed = nil
    let verified = restoration.checkpoint(session) { tracker.name(of: $0)?.nickname }
    if verified != saved || !restoration.retired.isEmpty {
      guard
        let token = store.checkpoint(verified, closed: restoration.retired, generation: generation)
      else { return }
      self.generation = token
      saved = verified
      restoration.saved()
    }
    checkpointed = (spaces, session.anchors)
  }
}
