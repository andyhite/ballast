/// A contiguous run in Space order. Members are logical windows, never native tab hosts.
public struct StackGroup: Equatable, Sendable {
  public enum Direction: Sendable { case previous, next }

  public internal(set) var members: [WindowID]
  public internal(set) var active: WindowID

  package func member(_ direction: Direction) -> WindowID {
    let index = members.firstIndex(of: active)!
    let step = direction == .next ? 1 : members.count - 1
    return members[(index + step) % members.count]
  }

  mutating func cycle(_ direction: Direction) -> WindowID {
    active = member(direction)
    return active
  }
}

extension Space {
  func inactiveMembers(in layout: LayoutName) -> [WindowID] {
    guard layout != .floating else { return [] }
    return stackGroups.flatMap { group in group.members.filter { $0 != group.active } }
  }

  public func stackGroup(containing window: WindowID) -> StackGroup? {
    stackGroups.first { $0.members.contains(window) }
  }

  func groupIndex(containing window: WindowID) -> Int? {
    stackGroups.firstIndex { $0.members.contains(window) }
  }

  /// Remove only the source. Resolve the target again after a possible dissolution.
  mutating func group(_ source: WindowID, with target: WindowID) -> Bool {
    guard source != target, !floating.contains(source), !floating.contains(target),
      stackGroup(containing: target)?.members.contains(source) != true
    else { return false }
    leaveStack(source)
    windows.removeAll { $0 == source }
    if let index = groupIndex(containing: target) {
      let last = stackGroups[index].members.last!
      windows.insert(source, at: windows.firstIndex(of: last)! + 1)
      stackGroups[index].members.append(source)
      stackGroups[index].active = source
    } else {
      windows.insert(source, at: windows.firstIndex(of: target)! + 1)
      stackGroups.append(StackGroup(members: [target, source], active: source))
    }
    return true
  }

  /// The caller removes the window from Space order. Return its last surviving sibling
  /// so a detach without a destination can place it immediately after the run.
  @discardableResult
  mutating func leaveStack(_ window: WindowID) -> WindowID? {
    sessionStackMembers.remove(window)
    if let key = restoringStack.first(where: { $0.value == window })?.key {
      restoringStack[key] = nil
    }
    guard let i = groupIndex(containing: window) else { return nil }
    let position = stackGroups[i].members.firstIndex(of: window)!
    stackGroups[i].members.remove(at: position)
    let last = stackGroups[i].members.last
    if stackGroups[i].members.count == 1 {
      stackGroups.remove(at: i)
    } else if stackGroups[i].active == window {
      let next = position % stackGroups[i].members.count
      stackGroups[i].active = stackGroups[i].members[next]
    }
    return last
  }

  /// An ordinary insertion must not split a stack or silently join it.
  mutating func insert(_ window: WindowID, at position: Int, movingLeft: Bool = false) {
    var slot = min(max(position, 0), windows.count)
    if slot > 0, slot < windows.count, let group = stackGroup(containing: windows[slot]),
      group.members.first != windows[slot]
    {
      let start = windows.firstIndex(of: group.members[0])!
      slot = movingLeft ? start : start + group.members.count
    }
    windows.insert(window, at: slot)
  }
}
