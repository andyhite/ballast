import CoreGraphics

package enum QuitRestoration {
  case immediate, recorded, paused, active

  package init(access: Bool, observing: Bool, paused: Bool) {
    if !access {
      self = .immediate
    } else if paused {
      self = .paused
    } else {
      self = observing ? .active : .recorded
    }
  }
}

package enum ExitPhase {
  case idle, menuRestore, systemRestore, ready

  package mutating func finish(hidden: [String]?, mayHaveRecords: @autoclosure () -> Bool)
    -> QuitDecision
  {
    defer { self = .ready }
    if self == .systemRestore { return .reply }
    if let hidden {
      guard !hidden.isEmpty else { return .exit }
      return .notify(
        "Ballast couldn’t restore these windows:\n\n" + hidden.joined(separator: "\n")
          + "\n\nReopen Ballast with Accessibility access to try again.")
    }
    guard mayHaveRecords() else { return .exit }
    return .confirm(
      "Some windows may stay hidden. Turn Accessibility access back on for Ballast before "
        + "quitting, or reopen Ballast with access to restore them.")
  }

  package mutating func confirm(quitAnyway: Bool) -> Bool {
    if !quitAnyway { self = .idle }
    return quitAnyway
  }
}

package enum QuitDecision: Equatable {
  case exit, reply
  case confirm(String)
  case notify(String)
}

extension SpaceSession {
  /// Finish on the original display generation, before the worker invalidates queued work.
  /// A display change or sleep still cancels the remaining moves and their pending anchors.
  package mutating func prepareForRestore(
    motion: inout FrameApplier, dragging: WindowID?, desktop: some SpaceDesktop,
    motionIsCurrent: () -> Bool, invalidate: () -> Void
  ) -> Bool {
    var saved = true
    if motion.isAnimating {
      var report = FrameReport()
      motion.advance(now: 0, client: desktop.client, report: &report, finish: true) { id in
        motionIsCurrent() && id != dragging && concealer.concealed[id] == nil
          && isShown(model.spaceID(containing: id)) && desktop.client.isAvailable(id.pid)
          && desktop.isConcealable(id) && desktop.client.isMinimized(id) == .success(false)
          && motionIsCurrent()
      }
      if report.hasCompletedResizes, motionIsCurrent() {
        saved = finishResizes(report, desktop: desktop)
      }
    }
    invalidate()

    // A later pass can omit a cooling owner. Include direct placements outside FrameApplier too.
    for space in model.spaces where isShown(space.id) {
      for id in space.windows {
        if let attempt = motion.uncertain[id] {
          if let target = attempt.target {
            recordStrip(id, target, desktop)
            // AX writes position first. A failed resize can leave only the origin changed.
            if target.origin != attempt.before.origin, target.size != attempt.before.size {
              recordStrip(id, CGRect(origin: target.origin, size: attempt.before.size), desktop)
            }
          }
          recordStrip(id, attempt.before, desktop)
        } else if let frame = motion.applied(id) {
          recordStrip(id, frame, desktop)
        }
      }
      for tile in placedFrames[space.id] ?? [] {
        recordStrip(tile.window, tile.frame, desktop)
      }
    }
    return saved
  }

  private mutating func recordStrip(_ id: WindowID, _ frame: CGRect, _ desktop: some SpaceDesktop) {
    guard concealer.concealed[id] == nil, !Concealer.isReachable(frame, on: desktop.screens),
      !isComparing(id), desktop.canRecordHide(id)
    else { return }
    concealer.insert(id, Concealment(method: .unverified, restore: frame, strip: true))
  }
}
