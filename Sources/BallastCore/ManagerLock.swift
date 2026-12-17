import Foundation

/// One user's exclusive claim on managing windows, held from launch until the process exits.
///
/// `LaunchPolicy` reads AppKit's list of running copies, which omits a directly run binary until
/// after it has decided. The kernel releases this lock when its holder exits or crashes, so it is
/// exact for every launch route.
public final class ManagerLock: Sendable {
  public static var defaultURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appending(path: "Library/Application Support/Ballast/manager.lock")
  }

  private let descriptor: Int32

  /// Claims the lock. Returns nil only when another holder has it.
  ///
  /// A file that cannot be opened counts as claimed: an unwritable folder must not stop Ballast
  /// from starting.
  public init?(url: URL = defaultURL) {
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    // Close-on-exec: a helper that inherited the descriptor would hold the lock past our exit.
    descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    if descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
      close(descriptor)
      return nil
    }
  }

  deinit {
    if descriptor >= 0 { close(descriptor) }
  }
}
