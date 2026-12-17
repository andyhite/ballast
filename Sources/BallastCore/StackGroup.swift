/// A contiguous run in Space order. Members are logical windows, never native tab hosts.
public struct StackGroup: Equatable, Sendable {
  public enum Direction: Sendable { case previous, next }

  public internal(set) var members: [WindowID]
  public internal(set) var active: WindowID

  package func member(_ direction: Direction) -> WindowID? {
    guard members.count > 1, let index = members.firstIndex(of: active) else { return nil }
    let step = direction == .next ? 1 : members.count - 1
    return members[(index + step) % members.count]
  }

  mutating func cycle(_ direction: Direction) -> WindowID? {
    guard let next = member(direction) else { return nil }
    active = next
    return active
  }
}

extension Space {
  func run(of group: StackGroup) -> Range<Int>? {
    guard group.members.count > 1, group.members.contains(group.active),
      let first = group.members.first, let start = windows.firstIndex(of: first),
      windows[start...].starts(with: group.members)
    else { return nil }
    return start..<(start + group.members.count)
  }

  var validStacks: Bool { stackGroups.allSatisfy { run(of: $0) != nil } }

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
      validStacks, let old = windows.firstIndex(of: source),
      stackGroup(containing: target)?.members.contains(source) != true,
      let end = windows.firstIndex(of: stackGroup(containing: target)?.members.last ?? target)
    else { return false }
    leaveStack(source)
    windows.remove(at: old)
    windows.insert(source, at: old < end ? end : end + 1)
    if let index = groupIndex(containing: target) {
      stackGroups[index].members.append(source)
      stackGroups[index].active = source
    } else {
      stackGroups.append(StackGroup(members: [target, source], active: source))
    }
    return true
  }

  /// The caller removes the window from Space order. Return its last surviving sibling
  /// so a detach without a destination can place it immediately after the run.
  @discardableResult
  mutating func leaveStack(_ window: WindowID) -> WindowID? {
    let index = groupIndex(containing: window)
    if let index, run(of: stackGroups[index]) == nil { return nil }
    sessionStackMembers.remove(window)
    if let key = restoringStack.first(where: { $0.value == window })?.key {
      restoringStack[key] = nil
    }
    guard let i = index, let position = stackGroups[i].members.firstIndex(of: window)
    else { return nil }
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
      guard let range = run(of: group) else { return }
      slot = movingLeft ? range.lowerBound : range.upperBound
    }
    windows.insert(window, at: slot)
  }
}
