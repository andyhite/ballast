import AppKit

/// An application a rule can target, identified by bundle ID.
struct RuleApplication: Identifiable, Sendable {
  let id: String
  let name: String
  let running: Bool
  let path: String?

  /// The installed list kept for the session, and the one scan that may be refreshing it.
  @MainActor private static var installed: [RuleApplication] = []
  @MainActor private static var scan: Task<[RuleApplication], Never>?

  /// Publishes running apps (with any installed list already kept) at once, then again when the
  /// installed scan ends. Disk and Spotlight work runs off the main actor, one scan at a time.
  @MainActor
  static func load(publish: (_ apps: [RuleApplication]) -> Void) async {
    var running: [RuleApplication] = []
    var hidden: Set<String> = []
    for app in NSWorkspace.shared.runningApplications {
      guard let id = app.bundleIdentifier else { continue }
      // Match the regular applications WindowObserver can manage.
      guard app.activationPolicy == .regular else {
        hidden.insert(id)
        continue
      }
      let name =
        app.localizedName
        ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? id
      running.append(
        RuleApplication(id: id, name: name, running: true, path: app.bundleURL?.path))
    }
    publish(merged(running: running, hidden: hidden, installed: installed))
    let task = scan ?? Task.detached(priority: .userInitiated) { installedApplications() }
    scan = task
    installed = await task.value
    scan = nil
    publish(merged(running: running, hidden: hidden, installed: installed))
  }

  /// Running apps win over installed ones; `hidden` bundle IDs (running without windows) are
  /// left out. Deduped by bundle ID, sorted by name.
  static func merged(
    running: [RuleApplication], hidden: Set<String>, installed: [RuleApplication]
  ) -> [RuleApplication] {
    var apps: [String: RuleApplication] = [:]
    for app in running { apps[app.id] = app }
    for app in installed where apps[app.id] == nil && !hidden.contains(app.id) {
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
    let mdfind = output(
      of: URL(fileURLWithPath: "/usr/bin/mdfind"),
      arguments: ["kMDItemContentTypeTree == 'com.apple.application-bundle'"], deadline: 3)
    paths.formUnion(spotlightApplicationPaths(in: mdfind ?? ""))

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

  /// A tool's standard output, or nil when it cannot start or is still running at the deadline
  /// (it is then terminated).
  static func output(of tool: URL, arguments: [String], deadline: TimeInterval) -> String? {
    let process = Process()
    process.executableURL = tool
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + deadline, execute: timeout)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    timeout.cancel()
    guard process.terminationReason == .exit else { return nil }
    return String(decoding: data, as: UTF8.self)
  }

  /// Top-level app bundles in `mdfind` output; nested helper apps and developer tools are dropped.
  static func spotlightApplicationPaths(in output: String) -> [String] {
    output.split(separator: "\n").map(String.init).filter {
      $0.hasSuffix(".app") && !$0.dropLast(4).contains(".app/")
        && !$0.contains("/Library/Developer/")
    }
  }
}
