/// Worker-local. Only an ordinary publication can reuse a completed save. Transition
/// saves go straight through SpaceSession.save and invalidate reuse even on rollback.
package final class RecoveryCheckpoint {
  private struct Inputs {
    let spaces: [Space]
    let focused: SpaceID
    let concealed: [WindowID: Concealment]
    let anchors: [WindowID: WindowAnchor]
    let carried: Recovery

    func matches(_ session: SpaceSession, on desktop: some SpaceDesktop) -> Bool {
      guard focused == session.model.focusedSpace, spaces == session.model.spaces,
        concealed == session.concealer.concealed, anchors == session.anchors,
        carried.sameCheckpoint(as: desktop.carried)
      else { return false }
      // An unchanged logical tile can have a new physical host or a listing gap.
      let keys = desktop.savedKeys
      func current(_ id: WindowID) -> Bool {
        guard let key = keys[id] else { return false }
        return desktop.key(id) == key
      }
      return spaces.allSatisfy { $0.windows.allSatisfy(current) && $0.attached.allSatisfy(current) }
        && concealed.keys.allSatisfy { session.model.spaceID(containing: $0) != nil || current($0) }
    }
  }

  private var previous: Inputs?
  private var saved: RecoveryState?

  package init() {}

  package func save(
    _ session: SpaceSession, to desktop: some SpaceDesktop, publishing: Bool
  ) -> Bool {
    if publishing, session.borrowed.isEmpty, previous?.matches(session, on: desktop) == true {
      return true
    }
    previous = nil
    guard session.save(to: desktop) else { return false }
    if session.borrowed.isEmpty {
      previous = Inputs(
        spaces: session.model.spaces, focused: session.model.focusedSpace,
        concealed: session.concealer.concealed, anchors: session.anchors, carried: desktop.carried)
    }
    return true
  }

  package func persist(_ state: RecoveryState, write: () throws -> Void) rethrows {
    previous = nil
    guard saved != state else { return }
    try write()
    saved = state
  }
}
