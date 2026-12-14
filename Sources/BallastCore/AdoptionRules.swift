/// What Ballast does with a window the first time it sees it. Decided once, at adoption: a
/// window already in a Space is never ruled again, so a manual move or a display change cannot
/// be undone by a rule.
public enum Adoption: Equatable, Sendable {
  /// Never tracked, so never moved, tiled, hidden or resized.
  case ignore
  /// Joins `space` (nil: the focused Space), floating or tiled.
  case place(space: SpaceID?, floating: Bool)
}

extension Configuration {
  /// The rule for an app, if any. Rules are keyed by bundle identifier.
  public func rule(for bundleID: String?) -> AppRule? {
    bundleID.flatMap { id in appRules.first { $0.bundleID == id } }
  }

  /// True when `bundleID` has an ignore rule.
  public func ignores(_ bundleID: String?) -> Bool { rule(for: bundleID)?.policy == .ignore }

  /// Decides a new window of `bundleID`. A window that cannot be resized never tiles, whatever
  /// the rule says, since a tile it cannot fill would only overlap its neighbours. Panels and
  /// dialogs never get here: only standard windows are adopted at all.
  public func adoption(of bundleID: String?, resizable: Bool) -> Adoption {
    let rule = rule(for: bundleID)
    if rule?.policy == .ignore { return .ignore }
    let floating = rule?.policy == .float || !resizable
    return .place(space: rule?.space.map(SpaceID.init(rawValue:)), floating: floating)
  }

  /// Adds a rule, replacing the one for the same bundle identifier.
  public mutating func setRule(_ rule: AppRule) {
    if let i = appRules.firstIndex(where: { $0.bundleID == rule.bundleID }) {
      appRules[i] = rule
    } else {
      appRules.append(rule)
    }
  }

  public mutating func removeRule(bundleID: String) {
    appRules.removeAll { $0.bundleID == bundleID }
  }
}

extension SpaceModel {
  /// Adopts a new window as decided. A rule naming a Space the model no longer has falls back
  /// to the focused one, so no window is lost. False for an ignored window or one already
  /// tracked; nothing changes then.
  @discardableResult
  public mutating func adopt(_ window: WindowID, as adoption: Adoption) -> Bool {
    guard case .place(let target, let floating) = adoption else { return false }
    return adopt(window, into: target.flatMap { space($0) == nil ? nil : $0 }, floating: floating)
  }
}
