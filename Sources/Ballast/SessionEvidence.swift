import ApplicationServices
import BallastCore
import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// One opt-in pass over already discovered windows. No title, nickname, role or AXIdentifier
/// (even a UUID-shaped one) proves that an app will reuse it for the same document.
enum SessionEvidence {
  /// A partial pass could hide a competitor. Keep unresolved windows in the matcher's app
  /// index, and return no batch at all if we cannot address every identified window.
  static func collect(
    enabled: Bool, listed: Set<WindowID>, loadKey: () -> SymmetricKey?,
    bundles: Set<String>? = nil, bundleID: (Int32) -> String?, windowKey: (WindowID) -> WindowKey?,
    read: (WindowID, String) -> String?
  ) -> [WindowKey: SessionMatcher.Identity]? {
    guard enabled, listed.count <= SessionHint.windowLimit else { return nil }
    if listed.isEmpty { return [:] }
    guard let key = loadKey(), key.bitCount == 256 else { return nil }
    var result: [WindowKey: SessionMatcher.Identity] = [:]
    for id in listed {
      guard let bundle = bundleID(id.pid), bundles?.contains(bundle) != false,
        bundle.utf8.count <= 255,
        bundle.wholeMatch(of: /[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+/) != nil
      else { continue }
      guard let window = windowKey(id) else { return nil }
      let app = fingerprint(.app, bundle: bundle, key: key)
      let document = read(window.id, kAXDocumentAttribute).flatMap(documentPath).map {
        fingerprint(.document, bundle: bundle, value: $0, key: key)
      }
      result[window] = SessionMatcher.Identity(app: app, document: document)
    }
    return result
  }

  enum Domain: String { case app, document, durableWindow }

  /// Bundle IDs cannot contain NUL. The separators keep the domain, app and value distinct.
  static func fingerprint(
    _ domain: Domain, bundle: String, value: String = "", key: SymmetricKey
  ) -> Data {
    let input = "Ballast.session.v1\0\(domain.rawValue)\0\(bundle)\0\(value)"
    return Data(HMAC<SHA256>.authenticationCode(for: Data(input.utf8), using: key))
  }

  /// Parse only; never resolve symlinks, contact a server or open the document. AXDocument
  /// may also contain a web URL, an unsaved item, or an ephemeral file reference.
  private static func documentPath(_ raw: String) -> String? {
    guard raw.utf8.count <= 4096, raw.hasPrefix("file:///"),
      let url = URLComponents(string: raw, encodingInvalidCharacters: false),
      url.query == nil, url.fragment == nil,
      !url.percentEncodedPath.lowercased().contains("%2f"),
      let path = url.percentEncodedPath.removingPercentEncoding,
      path.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    var components = path.lowercased().dropFirst().split(
      separator: "/", omittingEmptySubsequences: false)
    let directory = components.last == ""
    if directory { components.removeLast() }
    // The writable roots also appear under the Data volume's mount point.
    let parts =
      components.starts(with: ["system", "volumes", "data"])
      ? components.dropFirst(3) : components[...]
    guard parts.count >= 2, let root = parts.first, let name = parts.last,
      !["var", "private", "dev", ".file"].contains(root),
      !parts.contains(where: { part in
        [
          "", ".", "..", ".trash", ".trashes", ".temporaryitems", "autosave information", "caches",
          "tmp", "temp",
        ].contains(part)
          || [".tmp", ".temp", ".part", ".download", ".crdownload"].contains(where: part.hasSuffix)
      }),
      !name.hasPrefix("~$"), !name.hasSuffix("~"), !directory || isPackage(name)
    else { return nil }
    return directory ? String(path.dropLast()) : path
  }

  private static func isPackage(_ name: Substring) -> Bool {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
    let ext = String(name[name.index(after: dot)...])
    // Some document types are registered only while the creating app is installed.
    if ["rtfd", "logicx", "xcodeproj", "xcworkspace", "fcpbundle"].contains(ext) { return true }
    guard let type = UTType(filenameExtension: ext) else { return false }
    return type.conforms(to: .package) && !type.conforms(to: .bundle)
  }
}
