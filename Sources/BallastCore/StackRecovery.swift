/// The containing SavedSpace owns the run. Keys name the current native tab host, not
/// the logical tile number, which can change between Ballast sessions.
struct SavedStack: Codable, Equatable, Sendable {
  let members: [WindowKey]
  let active: WindowKey

  func removing(_ closed: Set<WindowKey>) -> Self? {
    guard !closed.isEmpty else { return self }
    let kept = members.filter { !closed.contains($0) }
    guard kept.count > 1 else { return nil }
    return Self(members: kept, active: closed.contains(active) ? kept[0] : active)
  }

  /// Keep a user's selection over a late arrival, but not a temporary fallback.
  func selectionOverride(in space: Space) -> WindowID? {
    guard let first = members.lazy.compactMap({ space.restoringStack[$0] }).first,
      let current = space.stackGroup(containing: first)?.active,
      current != (space.restoringStack[active] ?? first)
    else { return nil }
    return current
  }
}

extension Space {
  mutating func stopRestoring(_ members: [WindowID]) {
    guard !restoringStack.isEmpty else { return }
    restoringStack = restoringStack.filter { !members.contains($0.value) }
  }

  /// Only the arrival moves. The earlier matches still form a contiguous run because
  /// ordinary moves, closures and detachments retire their links in leaveStack.
  mutating func restoreStack(
    _ saved: SavedStack, arriving window: WindowID, key: WindowKey, complete: Bool
  ) {
    defer {
      if complete { for member in saved.members { restoringStack[member] = nil } }
    }
    guard !floating.contains(window) else { return }
    let selected = saved.selectionOverride(in: self)
    restoringStack[key] = window
    let members = saved.members.compactMap { restoringStack[$0] }
    guard let anchor = members.first(where: { $0 != window }) else { return }
    windows.removeAll { $0 == window }
    let start = windows.firstIndex(of: anchor)!
    let offset = members.firstIndex(of: window)!
    windows.insert(window, at: start + offset)
    let active = selected ?? restoringStack[saved.active] ?? members[0]
    if let i = groupIndex(containing: anchor) {
      // The live run may also have windows appended since startup.
      stackGroups[i].members.insert(window, at: offset)
      stackGroups[i].active = active
    } else {
      stackGroups.append(StackGroup(members: members, active: active))
    }
  }
}

extension RecoveryState.SavedSpace {
  mutating func saveStacks(
    in space: Space, live: [(WindowID, WindowKey)], pending: [SavedStack]
  ) {
    guard !space.stackGroups.isEmpty || !pending.isEmpty else { return }
    let keys = Dictionary(uniqueKeysWithValues: live)
    if !pending.isEmpty {
      let unmatched = Set(windows).subtracting(keys.values)
      func current(_ old: WindowKey) -> WindowKey? {
        guard let id = space.restoringStack[old] else { return unmatched.contains(old) ? old : nil }
        guard let key = keys[id], key.pid == old.pid, key.started == old.started else { return nil }
        return key
      }
      for saved in pending {
        var members = saved.members.compactMap(current)
        // The restored members form a prefix; user additions follow even the missing siblings.
        let matches = saved.members.lazy.compactMap { space.restoringStack[$0] }
        if let first = matches.first, let group = space.stackGroup(containing: first) {
          for id in group.members.dropFirst(matches.count) {
            if let key = keys[id] { members.append(key) }
          }
        }
        guard members.count > 1 else { continue }
        let selected = saved.selectionOverride(in: space).flatMap { keys[$0] }
        let active = selected ?? current(saved.active) ?? members[0]
        stackGroups.append(SavedStack(members: members, active: active))
      }
    }
    for group in space.stackGroups {
      let members = group.members.compactMap { keys[$0] }
      guard members.count > 1, !stackGroups.contains(where: { $0.members.contains(members[0]) })
      else { continue }
      stackGroups.append(SavedStack(members: members, active: keys[group.active] ?? members[0]))
    }
    // Interleaving by old rank can land a missing sibling across a user-moved neighbor.
    // Keep the live tile in place and put only missing windows back into its run.
    if live.count != windows.count {
      let present = Set(keys.values)
      for group in stackGroups where !windows.contains(group.members) {
        guard let anchor = group.members.first(where: present.contains) else { continue }
        windows.removeAll { $0 != anchor && group.members.contains($0) }
        let index = windows.firstIndex(of: anchor)!
        windows.replaceSubrange(index...index, with: group.members)
      }
    }
  }
}
