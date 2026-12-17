import CoreGraphics
import Foundation

/// The picker can distinguish a window that went away from one that cannot fit.
public enum CompareRefusal: Error, Equatable, Sendable {
  case wrongPhase
  case unavailable(WindowID)
  case notOnDesktop(WindowID)
  case duplicate
  case invalidSize
  case tooNarrow
  case tooShort
}

/// A temporary placement, never a Space or a change to a Space's layout.
public struct CompareSession: Equatable, Sendable {
  /// Snapshot before the first move. The Space retains the order and floating membership;
  /// the logical frame, not a parking position, is what a floating window gets back.
  public struct Home: Equatable, Sendable {
    public let window: WindowID
    public let space: Space
    public let screen: UInt32
    public let layout: SpaceLayoutState
    public let frame: CGRect
    public let visible: Bool

    fileprivate init(
      _ window: WindowID, in spaces: SpaceSession, input: LayoutInput, hidden: Bool = false
    ) throws(CompareRefusal) {
      guard let id = spaces.model.memberSpaceID(containing: window),
        let space = spaces.model.space(id), let setup = spaces.setup.current,
        let screen = setup.display(of: id),
        let resolved = setup.resolution.spaces[id], let current = input.frames[window]
      else { throw .unavailable(window) }
      let concealed = spaces.concealer.concealed[window]
      let frame = concealed?.restore ?? current
      guard !frame.isEmpty, frame.minX.isFinite, frame.minY.isFinite, frame.maxX.isFinite,
        frame.maxY.isFinite
      else { throw .invalidSize }
      self.window = window
      self.space = space
      self.screen = screen
      self.frame = frame
      visible =
        spaces.isShown(id) && concealed == nil && !spaces.overflowed.contains(window) && !hidden
      let key = LayoutKey(space: id, screen: screen)
      if let state = spaces.layoutStates[key] {
        layout = state
      } else {
        var state = SpaceLayoutState(layout: resolved.layout)
        state.applyPreferences(input.preferences, replacing: LayoutPreferences())
        layout = state
      }
    }
  }

  public enum Exit: Equatable, Sendable {
    case dismiss
    case navigate(SpaceID)
    case activated(WindowID)
    case interrupted
  }

  public struct Restoration: Equatable, Sendable {
    public let original: Home?
    public let borrowed: Home?
    public let exit: Exit

    /// Navigation and third-window activation already have a destination. Don't override it.
    public var activate: WindowID? { exit == .dismiss ? original?.window : nil }
  }

  public enum Phase: Equatable, Sendable {
    case idle
    case picking(Home, CompareSplit)
    case active(Home, Home, CompareSplit)
    case returning(Restoration)
  }

  /// A callback belongs to this presentation, even when the next one uses the same pair.
  public private(set) var id: UUID?
  public private(set) var phase: Phase = .idle

  public var handlesEscape: Bool {
    if case .picking = phase { return true }
    return false
  }

  public init() {}

  public var reservedSource: WindowFrame? {
    guard case .active(let left, let right, _) = phase, right.visible, right.screen != left.screen
    else { return nil }
    return WindowFrame(right.window, right.frame)
  }

  /// Supply the focused display's layout input with frames for the live windows being checked.
  public mutating func start(
    focused: WindowID, in spaces: SpaceSession, input: LayoutInput, fixed: Set<WindowID> = [],
    pickerMinimum: CGSize = LayoutGeometry.minimumTile
  ) throws(CompareRefusal) {
    guard case .idle = phase else { throw .wrongPhase }
    let home = try Home(focused, in: spaces, input: input)
    guard home.visible, focused == spaces.model.focusTarget else { throw .unavailable(focused) }
    let split = try CompareSplit(
      input: input, left: focused, fixed: fixed, pickerMinimum: pickerMinimum)
    id = UUID()
    phase = .picking(home, split)
  }

  /// Preview without committing. At acceptance use fresh frames and membership and assign
  /// the result only on success. `hidden` covers invisibility outside Ballast's own hides.
  public func selecting(
    _ window: WindowID, in spaces: SpaceSession, input: LayoutInput, fixed: Set<WindowID> = [],
    hidden: Bool = false
  ) throws(CompareRefusal) -> Self {
    guard case .picking(let left, let picker) = phase else { throw .wrongPhase }
    guard window != left.window else { throw .duplicate }
    let current = try Home(left.window, in: spaces, input: input)
    guard current.space.id == left.space.id, current.screen == left.screen, current.visible else {
      throw .unavailable(left.window)
    }
    let right = try Home(window, in: spaces, input: input, hidden: hidden)
    var fixed = fixed
    if picker.leftIsFixed { fixed.insert(left.window) }
    var split = try CompareSplit(input: input, left: left.window, right: window, fixed: fixed)
    if !picker.leftIsFixed { try split.requireWidth(picker.minimumLeftWidth, onLeft: true) }
    var result = self
    result.phase = .active(left, right, split)
    return result
  }

  mutating func fit(_ actual: CGRect, in pane: CGRect, for window: WindowID)
    throws(CompareRefusal) -> CompareSplit
  {
    guard actual.height <= pane.height else { throw .tooShort }
    switch phase {
    case .picking(let left, var split):
      try split.requireWidth(actual.width, onLeft: true)
      phase = .picking(left, split)
      return split
    case .active(let left, let right, var split):
      try split.requireWidth(actual.width, onLeft: window == left.window)
      phase = .active(left, right, split)
      return split
    case .idle, .returning: throw .wrongPhase
    }
  }

  public mutating func resize(by delta: CGFloat) {
    guard case .active(let left, let right, var split) = phase else { return }
    split.resize(by: delta)
    phase = .active(left, right, split)
  }

  /// Issue at most one return, retaining the plan until the desktop confirms restoration.
  public mutating func end(_ exit: Exit, in model: SpaceModel) -> Restoration? {
    let original: Home
    let borrowed: Home?
    switch phase {
    case .idle, .returning: return nil
    case .picking(let left, _): (original, borrowed) = (left, nil)
    case .active(let left, let right, _): (original, borrowed) = (left, right)
    }
    if case .activated(let id) = exit, id == original.window || id == borrowed?.window {
      return nil
    }
    func survivor(_ home: Home) -> Home? {
      model.spaceID(containing: home.window) == nil ? nil : home
    }
    let plan = Restoration(
      original: survivor(original), borrowed: borrowed.flatMap(survivor), exit: exit)
    id = nil
    phase = .returning(plan)
    return plan
  }

  public mutating func returned() {
    if case .returning = phase { phase = .idle }
  }
}
