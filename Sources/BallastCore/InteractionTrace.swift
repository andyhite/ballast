import Foundation
import Synchronization
import os

/// One correlation per input. Task-local only for synchronous calls; queue hops capture it explicitly.
package final class InteractionTrace: Sendable {
  package enum Phase: Sendable {
    case shortcut, queue, command, poll, focus, spaceSwitch, drag, motion, publication, overlay
    case notification

    var name: StaticString {
      switch self {
      case .shortcut: "Shortcut dispatch"
      case .queue: "Command queue"
      case .command: "Worker command"
      case .poll: "Poll"
      case .focus: "Focus"
      case .spaceSwitch: "Space switch"
      case .drag: "Drag"
      case .motion: "Motion"
      case .publication: "Publication"
      case .overlay: "Overlay"
      case .notification: "Notification"
      }
    }
  }

  package enum Outcome: Sendable {
    case completed, refused, expired, dropped, cancelled

    var name: StaticString {
      switch self {
      case .completed: "Command completed"
      case .refused: "Command refused"
      case .expired: "Command expired"
      case .dropped: "Command dropped"
      case .cancelled: "Command cancelled"
      }
    }
  }

  package enum Request: Sendable {
    case read, write, list, identity, notification, action, frameRead, frameWrite
  }

  package struct Counts: Equatable, Sendable {
    package var read = 0
    package var write = 0
    package var list = 0
    package var identity = 0
    package var notification = 0
    package var action = 0
    package var frameRead = 0
    package var frameWrite = 0

    func since(_ before: Self) -> Self {
      Self(
        read: read - before.read, write: write - before.write, list: list - before.list,
        identity: identity - before.identity, notification: notification - before.notification,
        action: action - before.action, frameRead: frameRead - before.frameRead,
        frameWrite: frameWrite - before.frameWrite)
    }
  }

  package enum Event: Equatable, Sendable {
    case begin(Phase)
    case end(Phase, Counts)
    case firstSubmission
    case outcome(Outcome)
  }

  private static let enabled = ProcessInfo.processInfo.environment["BALLAST_SIGNPOSTS"] == "1"
  private static let log = OSLog(subsystem: AppIdentity.bundleIdentifier, category: "interactions")
  private static let sequence = Atomic<UInt64>(0)
  @TaskLocal package static var current: InteractionTrace?

  package static func live() -> InteractionTrace? {
    guard enabled, log.signpostsEnabled else { return nil }
    let number = sequence.wrappingAdd(1, ordering: .relaxed).newValue
    return InteractionTrace { event in
      let id = OSSignpostID(number)
      switch event {
      case .begin(let phase):
        os_signpost(.begin, log: log, name: phase.name, signpostID: id)
      case .end(let phase, let ax):
        os_signpost(
          .end, log: log, name: phase.name, signpostID: id,
          "AX read=%d write=%d list=%d identity=%d notify=%d action=%d frameRead=%d frameWrite=%d",
          ax.read, ax.write, ax.list, ax.identity, ax.notification, ax.action, ax.frameRead,
          ax.frameWrite)
      case .firstSubmission:
        os_signpost(.event, log: log, name: "First feedback submitted", signpostID: id)
      case .outcome(let outcome):
        os_signpost(.event, log: log, name: outcome.name, signpostID: id)
      }
    }
  }

  private let record: @Sendable (Event) -> Void
  private let requests = Mutex(Counts())
  private let submitted = Atomic<Bool>(false)
  // Only the current owner can supply default completion. The next queue may start
  // before the previous interval ends. Polls and notifications never own a command.
  private enum CommandState { case inactive, shortcut, queued, worker, main }
  private let command = Mutex(CommandState.inactive)

  package init(record: @escaping @Sendable (Event) -> Void) {
    self.record = record
  }

  package var counts: Counts { requests.withLock { $0 } }

  package func request(_ category: Request) {
    requests.withLock {
      switch category {
      case .read: $0.read += 1
      case .write: $0.write += 1
      case .list: $0.list += 1
      case .identity: $0.identity += 1
      case .notification: $0.notification += 1
      case .action: $0.action += 1
      case .frameRead: $0.frameRead += 1
      case .frameWrite: $0.frameWrite += 1
      }
    }
  }

  /// A request or UI transaction was submitted, not necessarily accepted or displayed.
  package func feedback() {
    if !submitted.exchange(true, ordering: .relaxed) { record(.firstSubmission) }
  }

  package static func interval(
    _ phase: Phase, using trace: InteractionTrace? = current ?? live(), _ work: () -> Void
  ) {
    guard let trace else { return work() }
    trace.measure(phase, work)
  }

  package func measure<T>(_ phase: Phase, _ work: () throws -> T) rethrows -> T {
    if phase == .shortcut { command.withLock { $0 = .shortcut } }
    let before = counts
    record(.begin(phase))
    defer {
      record(.end(phase, phase == .shortcut ? Counts() : counts.since(before)))
      if phase == .shortcut { finish(.completed, by: .shortcut) }
    }
    return try Self.$current.withValue(self, operation: work)
  }

  package static func enqueue() -> InteractionTrace? {
    guard let trace = current ?? live() else { return nil }
    trace.command.withLock { $0 = .queued }
    trace.record(.begin(.queue))
    return trace
  }

  package static func execute(_ trace: InteractionTrace?, _ work: () -> Void) {
    guard let trace else { return work() }
    trace.record(.end(.queue, Counts()))
    trace.command.withLock { $0 = .worker }
    trace.measure(.command, work)
    trace.finish(.completed, by: .worker)
  }

  /// Transfer a decision, not an acknowledgement or a later feedback submission.
  package static func decideOnMain(_ decide: @escaping @MainActor @Sendable () -> Void) {
    guard let trace = current else { return DispatchQueue.main.async(execute: decide) }
    trace.command.withLock { $0 = .main }
    DispatchQueue.main.async {
      $current.withValue(trace) { decide() }
      trace.finish(.completed, by: .main)
    }
  }

  package func finish(_ result: Outcome) {
    finish(result, by: nil)
  }

  private func finish(_ result: Outcome, by owner: CommandState?) {
    let first = command.withLock { state in
      guard state != .inactive, state != .queued, owner == nil || owner == state else {
        return false
      }
      state = .inactive
      return true
    }
    if first { record(.outcome(result)) }
  }

  deinit {
    if command.withLock({ $0 == .queued }) {
      record(.end(.queue, Counts()))
      record(.outcome(.cancelled))
    }
  }
}
