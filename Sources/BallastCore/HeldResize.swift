import Foundation

/// Repeats a resize while its key is held. Every physical press gets its own lifetime, so a
/// step completion or timer left over from an earlier press, even of the same key, does nothing.
/// Main thread only.
@MainActor
public final class HeldResize {
  /// Delay before a held key repeats, and between repeats.
  public static let initialDelay: TimeInterval = 0.3
  public static let repeatInterval: TimeInterval = 0.05

  /// Runs one step of the named action. `done` must be called on the main thread, once, with
  /// whether the step changed anything (false at a minimum or the display edge).
  public var step: (_ name: String, _ done: @escaping @MainActor @Sendable (Bool) -> Void) -> Void =
    { _, done in done(false) }
  /// Runs `work` on the main thread after the delay.
  public var schedule: (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void = {
    delay, work in
    Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
      MainActor.assumeIsolated { work() }
    }
  }

  private var current: (id: Int, name: String)?
  private var presses = 0

  public init() {}

  /// A key went down: takes the first step now and repeats while it stays down.
  public func press(_ name: String) {
    presses += 1
    current = (presses, name)
    run(presses, name, after: Self.initialDelay)
  }

  /// A key came up: stops the chain if it is that key's.
  public func release(_ name: String) {
    if current?.name == name { current = nil }
  }

  /// Unregistration, recording, permission loss and quit: no chain survives.
  public func stop() { current = nil }

  private func run(_ id: Int, _ name: String, after delay: TimeInterval) {
    step(name) { [weak self] changed in
      guard let self, changed, self.current?.id == id else { return }
      self.schedule(delay) { [weak self] in
        guard let self, self.current?.id == id else { return }
        self.run(id, name, after: Self.repeatInterval)
      }
    }
  }
}
