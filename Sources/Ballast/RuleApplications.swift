import AppKit

/// An application a rule can target, identified by bundle ID.
struct RuleApplication: Identifiable, Sendable {
  let id: String
  let name: String
  let running: Bool
  let path: String?

  /// Installed (Spotlight plus standard folders) and running apps, deduped by bundle ID, sorted by name.
  /// Disk and Spotlight work runs off the main actor.
  @MainActor
  static func load() async -> [RuleApplication] {
    var apps: [String: RuleApplication] = [:]
    var nonWindowed: Set<String> = []
    for app in NSWorkspace.shared.runningApplications {
      guard let id = app.bundleIdentifier else { continue }
      // Match the regular applications WindowObserver can manage.
      guard app.activationPolicy == .regular else {
        nonWindowed.insert(id)
        continue
      }
      let name =
        app.localizedName
        ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? id
      apps[id] = RuleApplication(id: id, name: name, running: true, path: app.bundleURL?.path)
    }
    let installed = await Task.detached(priority: .userInitiated) { installedApplications() }.value
    for app in installed where apps[app.id] == nil && !nonWindowed.contains(app.id) {
      apps[app.id] = app
    }
    return apps.values.sorted {
      $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
  }

  private static func installedApplications() -> [RuleApplication] {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser.path
    var paths = Set<String>()
    for folder in [
      "/Applications", "/System/Applications", "/System/Library/CoreServices",
      "/Library/Applications", "\(home)/Applications",
    ] {
      let walker = fm.enumerator(
        at: URL(fileURLWithPath: folder),
        includingPropertiesForKeys: nil,
        options: [.skipsPackageDescendants, .skipsHiddenFiles])
      while let url = walker?.nextObject() as? URL {
        if url.pathExtension == "app" { paths.insert(url.path) }
      }
    }
    paths.formUnion(spotlightApplicationPaths())

    var result: [RuleApplication] = []
    for path in paths {
      guard let bundle = Bundle(path: path), let id = bundle.bundleIdentifier,
        !isAgent(bundle, key: "LSBackgroundOnly"), !isAgent(bundle, key: "LSUIElement")
      else { continue }
      let info = bundle.localizedInfoDictionary ?? [:]
      let name =
        (info["CFBundleDisplayName"] as? String)
        ?? bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
        ?? fm.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
      result.append(RuleApplication(id: id, name: name, running: false, path: path))
    }
    return result
  }

  private static func isAgent(_ bundle: Bundle, key: String) -> Bool {
    let value = bundle.object(forInfoDictionaryKey: key)
    return (value as? NSNumber)?.boolValue ?? (value as? NSString)?.boolValue ?? false
  }

  /// Top-level app bundles Spotlight knows about; nested helper apps are dropped.
  private static func spotlightApplicationPaths() -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
    process.arguments = ["kMDItemContentTypeTree == 'com.apple.application-bundle'"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter {
      $0.hasSuffix(".app") && !$0.dropLast(4).contains(".app/")
        && !$0.contains("/Library/Developer/")
    }
  }
}
