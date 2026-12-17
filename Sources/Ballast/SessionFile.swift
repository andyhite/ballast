import CryptoKit
import Darwin
import Foundation

/// One sealed session snapshot in its own private file. Only the latest is kept.
/// The file holds AES-GCM(nonce ‖ ciphertext ‖ tag) under an HKDF subkey of the session key.
struct SessionFile: Sendable {
  struct Failure: Error, Equatable {
    let reason: String
    static let authentication = Failure(reason: "session file cannot be opened")
  }

  static let maxPlaintext = 2 * 1024 * 1024
  private static let overhead = 28  // 12-byte nonce + 16-byte tag
  private static let domain = Data("ballast.session-file.v1".utf8)

  static var defaultURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appending(path: "Library/Application Support/Ballast/Session/latest")
  }

  let url: URL

  // One writer under SessionStore's lock. A crash must not leave an unerasable history.
  private var staging: URL {
    url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).pending")
  }

  init(url: URL = defaultURL) { self.url = url }

  private static func subkey(_ key: SymmetricKey) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: key, salt: domain, info: Data("seal".utf8), outputByteCount: 32)
  }

  /// nil only when the file does not exist. Anything else wrong throws.
  func read(using key: SymmetricKey) throws -> Data? {
    // O_NOFOLLOW refuses a symlink; O_NONBLOCK keeps a FIFO from blocking the open.
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    if fd < 0 {
      if errno == ENOENT { return nil }
      throw Failure(reason: "cannot open session file")
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw Failure(reason: "session file is not a regular file")
    }
    let limit = Self.maxPlaintext + Self.overhead
    guard info.st_size >= Self.overhead, info.st_size <= limit else {
      throw Failure(reason: "session file has an invalid size")
    }
    guard let bytes = try handle.read(upToCount: Int(info.st_size)), bytes.count == info.st_size
    else { throw Failure(reason: "cannot read session file") }
    do {
      let box = try AES.GCM.SealedBox(combined: bytes)
      return try AES.GCM.open(box, using: Self.subkey(key), authenticating: Self.domain)
    } catch {
      throw Failure.authentication
    }
  }

  /// Writes a 0600 temp file beside the target, then renames it over; failure keeps the old file.
  func replace(_ data: Data, using key: SymmetricKey) throws {
    guard data.count <= Self.maxPlaintext else { throw Failure(reason: "session is too large") }
    let sealed = try AES.GCM.seal(data, using: Self.subkey(key), authenticating: Self.domain)
    let parent = url.deletingLastPathComponent()
    // Only directories created here get 0700; an existing parent is left as it is.
    try FileManager.default.createDirectory(
      at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let temp = staging
    try remove(temp)
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw Failure(reason: "cannot create session file") }
    defer { unlink(temp.path) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: sealed.combined!)
    try handle.synchronize()
    try handle.close()
    guard rename(temp.path, url.path) == 0 else {
      throw Failure(reason: "cannot replace session file")
    }
  }

  func discardStaging() throws {
    try remove(staging)
  }

  /// Forget both the committed session and any interrupted replacement, never a directory.
  func erase() throws {
    try remove(url)
    try discardStaging()
  }

  private func remove(_ file: URL) throws {
    if unlink(file.path) != 0, errno != ENOENT {
      throw Failure(reason: "cannot erase session file")
    }
  }
}
