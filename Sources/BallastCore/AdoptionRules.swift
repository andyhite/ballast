import Foundation

/// How Ballast places a newly discovered window.
public enum Adoption: Equatable, Sendable {
  /// Tied to the focused Space (hidden and shown with it) but otherwise invisible to Ballast:
  /// never tiled, moved, resized, focused or shown.
  case attach
  /// Joins `space` (nil: the focused Space), floating or tiled.
  case place(space: SpaceID?, floating: Bool)

  /// Whether the decision floats the window; false for an attached one.
  public var floating: Bool { if case .place(_, let floating) = self { floating } else { false } }
}

extension Configuration {
  /// The rule for a window of an app: the first specific rule (one with a match) that matches
  /// its title or identifier, else the app's rule without a match. Keyed by bundle identifier.
  public func rule(for bundleID: String?, title: String? = nil, identifier: String? = nil)
    -> AppRule?
  {
    guard let bundleID else { return nil }
    var fallback: AppRule?
    for rule in appRules where rule.bundleID == bundleID {
      guard let match = rule.match else {
        fallback = rule
        continue
      }
      if match.matches(title: title, identifier: identifier) { return rule }
    }
    return fallback
  }

  /// Whether `draft`, once added, would decide a new window with this title and identifier:
  /// the same priority as `rule(for:)`, with an existing rule of the same identity replaced.
  /// Nothing is saved.
  public func wouldApply(_ draft: AppRule, title: String?, identifier: String?) -> Bool {
    if let existing = rule(for: draft.bundleID, title: title, identifier: identifier),
      existing.match != nil
    {
      return existing.id == draft.id
    }
    return draft.match?.matches(title: title, identifier: identifier) ?? true
  }

  /// True when the window has an Ignore rule, which attaches it.
  public func attaches(_ bundleID: String?, title: String? = nil, identifier: String? = nil)
    -> Bool
  {
    rule(for: bundleID, title: title, identifier: identifier)?.policy == .ignore
  }

  /// Decides a new window of `bundleID`. A window that cannot be resized never tiles, whatever
  /// the rule says, since a tile it cannot fill would only overlap its neighbours. The observer
  /// treats floating panels as fixed and attaches dialogs regardless of rules.
  public func adoption(
    of bundleID: String?, resizable: Bool, title: String? = nil, identifier: String? = nil,
    ruleDefaultSpace: SpaceID? = nil
  ) -> Adoption {
    let rule = rule(for: bundleID, title: title, identifier: identifier)
    return Self.placement(rule, resizable: resizable, ruleDefaultSpace: ruleDefaultSpace)
  }

  fileprivate static func placement(
    _ rule: AppRule?, resizable: Bool, ruleDefaultSpace: SpaceID?
  ) -> Adoption {
    if rule?.policy == .ignore { return .attach }
    let floating = rule?.policy == .float || rule?.policy == .immersive || !resizable
    let space = rule.flatMap { $0.space.map(SpaceID.init(rawValue:)) ?? ruleDefaultSpace }
    return .place(space: space, floating: floating)
  }

  /// Adds a rule, replacing the one with the same bundle identifier and match.
  public mutating func setRule(_ rule: AppRule) {
    if let i = appRules.firstIndex(where: { $0.id == rule.id }) {
      appRules[i] = rule
    } else {
      appRules.append(rule)
    }
  }

  public enum RuleEdit {
    case space(UInt64?)
    case policy(AppRule.Policy)
    case remove
  }

  /// Replay a row edit on the matching rule in the file, never on a captured copy.
  public mutating func editRule(_ id: AppRule.ID, _ edit: RuleEdit) throws {
    guard let index = appRules.firstIndex(where: { $0.id == id }) else {
      throw ConfigurationError(issues: [
        ConfigurationIssue(
          path: "appRules", message: "The rule for \(id.bundleID) no longer exists. Reload Config.")
      ])
    }
    switch edit {
    case .space(let space): appRules[index].space = space
    case .policy(let policy):
      guard policy != .immersive || appRules[index].match == nil else {
        throw ConfigurationError(issues: [
          ConfigurationIssue(
            path: "appRules", message: "Immersive applies to the whole app, not one window rule.")
        ])
      }
      appRules[index].policy = policy
      if policy == .immersive { appRules[index].space = nil }
    case .remove: appRules.removeAll { $0.id == id }
    }
  }
}

extension SpaceModel {
  /// Adopts a new window as decided. A rule naming a Space the model no longer has falls back
  /// to the focused one, so no window is lost. False for one already tracked; nothing changes.
  @discardableResult
  public mutating func adopt(_ window: WindowID, as adoption: Adoption) -> Bool {
    guard case .place(let target, let floating) = adoption else { return adoptAttached(window) }
    return adopt(window, into: target.flatMap { space($0) == nil ? nil : $0 }, floating: floating)
  }
}

/// Keep the opening rules and focused Space, not whatever is current when the title arrives.
package struct FirstTitleRules {
  private struct Pending {
    let rules: [Configuration.AppRule]
    let resizable: Bool
    let home: SpaceID
    let initial: Adoption
  }

  private var pending: [WindowID: Pending] = [:]

  package init() {}
  package var isEmpty: Bool { pending.isEmpty }
  package func contains(_ id: WindowID) -> Bool { pending[id] != nil }
  package mutating func cancel(_ id: WindowID) { pending[id] = nil }

  package mutating func opening(
    _ id: WindowID, config: Configuration, bundleID: String?, resizable: Bool,
    title: String?, identifier: String?, home: SpaceID
  ) -> Adoption {
    let rule = config.rule(for: bundleID, title: title, identifier: identifier)
    cancel(id)
    if rule?.match == nil, let bundleID {
      let rules = config.appRules.filter { $0.bundleID == bundleID && $0.match?.field == .title }
      if !rules.isEmpty {
        let initial = Configuration.placement(rule, resizable: resizable, ruleDefaultSpace: home)
        pending[id] = Pending(rules: rules, resizable: resizable, home: home, initial: initial)
        return initial
      }
    }
    return Configuration.placement(rule, resizable: resizable, ruleDefaultSpace: home)
  }

  /// A tab bar at opening is not an edit. A different host must not inherit the check.
  package mutating func reconcile<Bar>(
    _ change: NativeTabRouting<Bar>.Change, decisions: [WindowID: Adoption]
  ) {
    guard !pending.isEmpty else { return }
    for id in change.changedOwners { cancel(id) }
    for id in change.delta.detached.keys { cancel(id) }
    for id in change.delta.added where decisions[id] == nil { cancel(id) }
  }

  /// Called only for a distinct title. A miss consumes the opportunity too.
  package mutating func changed(_ id: WindowID, title: String, model: inout SpaceModel)
    -> Adoption?
  {
    guard let entry = pending.removeValue(forKey: id),
      let origin = model.spaceID(containing: id),
      let space = model.space(origin),
      space.stackGroup(containing: id) == nil,
      let rule = entry.rules.first(where: {
        $0.match?.matches(title: title, identifier: nil) == true
      })
    else { return nil }
    switch entry.initial {
    case .attach:
      guard model.isAttached(id) else { return nil }
    case .place(let target, let floating):
      guard origin == (target ?? entry.home), !model.isAttached(id),
        space.floating.contains(id) == floating
      else { return nil }
    }
    let decision = Configuration.placement(
      rule, resizable: entry.resizable, ruleDefaultSpace: entry.home)
    switch decision {
    case .attach:
      if !model.isAttached(id) {
        model.remove(id)
        model.adoptAttached(id, into: model.space(entry.home) == nil ? origin : entry.home)
      }
    case .place(let target, let floating):
      if model.isAttached(id) {
        model.remove(id)
        model.adopt(id, as: decision)
      } else {
        if let target, model.space(target) != nil { model.move(id, to: target) }
        model.setFloating(id, floating)
      }
    }
    return decision
  }
}
