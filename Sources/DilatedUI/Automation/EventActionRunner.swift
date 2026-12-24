import AppKit
import DilatedControl
import DilatedCore

/// Runs the Shortcuts and scripts behind event actions. Only the live one reaches the system.
public protocol EventActionRunner: Sendable {
  /// The names of the runnable files in the scripts folder.
  func scripts() -> [String]
  /// Creates the scripts folder if it's missing and shows it in Finder.
  @MainActor func openScriptsFolder() throws
  /// Returns once the script or Shortcut has finished, and throws when it couldn't run or failed.
  func run(_ action: EventAction, arguments: [String]) async throws
}

struct LiveEventActionRunner: EventActionRunner {
  /// Scripts only ever come from here. Settings hold a file name, never a path.
  var folder: @Sendable (_ create: Bool) throws -> URL = { create in
    try FileManager.default.url(
      for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: create)
  }
  var reveal: @MainActor @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) }
  var launchScript: @Sendable (URL, [String]) async throws -> Void = {
    try await LiveEventActionRunner.runUnixTask($0, arguments: $1)
  }
  var shortcut: @Sendable (String) async throws -> Void = {
    try await LiveEventActionRunner.runShortcut($0)
  }

  func scripts() -> [String] {
    guard let directory = try? folder(false),
      let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
    else { return [] }
    return names.filter { name in
      EventAction(event: .holdStarted, kind: .script, name: name).validationMessage == nil
        && Self.isRunnable(directory.appendingPathComponent(name))
    }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  @MainActor func openScriptsFolder() throws {
    let directory = try folder(true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    guard reveal(directory) else { throw InputError(String(localized: "Finder couldn't open it.")) }
  }

  func run(_ action: EventAction, arguments: [String]) async throws {
    if let problem = action.validationMessage { throw InputError(problem) }
    switch action.kind {
    case .shortcut: try await shortcut(action.name)
    case .script:
      let script = try folder(false).appendingPathComponent(action.name)
      guard Self.isRunnable(script) else {
        throw InputError(
          String(localized: "It isn't in the scripts folder, or it isn't executable."))
      }
      try await launchScript(script, arguments)
    }
  }

  /// Reads the mode bits. `access` would answer for this process, and the sandboxed app can't run
  /// these files itself.
  private static func isRunnable(_ url: URL) -> Bool {
    var info = stat()
    return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
      && info.st_mode & 0o111 != 0
  }

  /// Arguments go to the script as argv, so nothing in a hold's label is read by a shell.
  static func runUnixTask(_ script: URL, arguments: [String]) async throws {
    let task = try NSUserUnixTask(url: script)
    defer { withExtendedLifetime(task) {} }
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      task.execute(withArguments: arguments) { error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume()
        }
      }
    }
  }

  private static func runShortcut(_ name: String) async throws {
    #if MAS_CHANNEL
      try await openShortcut(name) { try await openWithoutActivating($0) }
    #else
      try await runShortcutCommand(name)
    #endif
  }

  #if !MAS_CHANNEL
    static func runShortcutCommand(
      _ name: String, executable: URL = URL(fileURLWithPath: "/usr/bin/shortcuts"),
      timeout: TimeInterval = 300
    ) async throws {
      guard
        let result = await SupervisedProcess.run(
          executable: executable, arguments: ["run", "--", name],
          environment: ProcessInfo.processInfo.environment, capture: .standardError,
          timeout: timeout)
      else { throw InputError(String(localized: "macOS couldn't start the shortcuts command.")) }
      guard !result.timedOut else {
        throw InputError(String(localized: "It didn't finish in time and was stopped."))
      }
      guard result.status == 0 else {
        let detail = String(decoding: result.output.prefix(300), as: UTF8.self)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        throw InputError(
          detail.isEmpty
            ? String(localized: "The Shortcut failed (\(String(result.status))).") : detail)
      }
    }
  #endif

  /// The App Store build can't start the `shortcuts` command, so it asks Shortcuts by URL.
  static func shortcutURL(_ name: String) -> URL? {
    // URLComponents leaves "+" alone, and Shortcuts would read it as a space.
    let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&=#?"))
    var components = URLComponents()
    components.scheme = "shortcuts"
    components.host = "run-shortcut"
    components.percentEncodedQueryItems = [
      URLQueryItem(name: "name", value: name.addingPercentEncoding(withAllowedCharacters: allowed))
    ]
    return components.url
  }

  static func openShortcut(
    _ name: String, open: @Sendable (URL) async throws -> Void
  ) async throws {
    guard let url = shortcutURL(name) else {
      throw InputError(String(localized: "That name can't be sent."))
    }
    try await open(url)
  }

  @MainActor private static func openWithoutActivating(_ url: URL) async throws {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    _ = try await NSWorkspace.shared.open(url, configuration: configuration)
  }
}
