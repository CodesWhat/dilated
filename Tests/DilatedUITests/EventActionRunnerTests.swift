import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

private final class Box<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [Value] = []
  var all: [Value] { lock.withLock { stored } }
  func add(_ value: Value) { lock.withLock { stored.append(value) } }
}

/// A temporary folder standing in for Application Scripts.
private struct ScriptFolder {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    "event-scripts-\(UUID().uuidString.prefix(8))")

  init() throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }
  func add(_ name: String, _ body: String = "#!/bin/sh\nexit 0\n", executable: Bool = true) throws {
    let file = url.appendingPathComponent(name)
    try Data(body.utf8).write(to: file)
    try FileManager.default.setAttributes(
      [.posixPermissions: executable ? 0o700 : 0o600], ofItemAtPath: file.path)
  }
  func runner() -> LiveEventActionRunner {
    let url = url
    var runner = LiveEventActionRunner()
    runner.folder = { _ in url }
    runner.reveal = { _ in false }
    runner.shortcut = { _ in throw InputError("not expected") }
    return runner
  }
  func remove() { try? FileManager.default.removeItem(at: url) }
}

private func script(_ name: String) -> EventAction {
  EventAction(event: .holdStarted, kind: .script, name: name)
}

@MainActor struct EventActionRunnerTests {
  /// Argument text a shell would act on if it ever saw it.
  private let awkward = ["hold-ended", "a b; $(exit 9) 'q' \"d\" *", ""]

  @Test func aScriptGetsItsArgumentsAsTheyAre() async throws {
    let folder = try ScriptFolder()
    defer { folder.remove() }
    let output = folder.url.appendingPathComponent(".output")
    try folder.add(
      "record", "#!/bin/sh\nprintf '%s\\n' \"$#\" \"$@\" > \"$(dirname \"$0\")/.output\"\n")
    try await folder.runner().run(script("record"), arguments: awkward)
    #expect(
      try String(contentsOf: output, encoding: .utf8)
        == "3\nhold-ended\na b; $(exit 9) 'q' \"d\" *\n\n")
  }

  @Test func aFailingMissingOrPlainFileThrows() async throws {
    let folder = try ScriptFolder()
    defer { folder.remove() }
    try folder.add("fails", "#!/bin/sh\nexit 3\n")
    try folder.add("plain", executable: false)
    try FileManager.default.createDirectory(
      at: folder.url.appendingPathComponent("directory"), withIntermediateDirectories: true)
    let runner = folder.runner()
    for name in ["fails", "plain", "directory", "absent", "../escape", "dilated-power"] {
      await #expect(throws: (any Error).self, "\(name)") {
        try await runner.run(script(name), arguments: [])
      }
    }
  }

  @Test func theListHasOnlyRunnableVisibleFiles() throws {
    let folder = try ScriptFolder()
    defer { folder.remove() }
    for name in ["b-10", "b-2", "a", ".hidden", "dilated-power"] { try folder.add(name) }
    try folder.add("plain", executable: false)
    try FileManager.default.createDirectory(
      at: folder.url.appendingPathComponent("directory"), withIntermediateDirectories: true)
    #expect(folder.runner().scripts() == ["a", "b-2", "b-10"])
    folder.remove()
    #expect(folder.runner().scripts().isEmpty)
  }

  @Test func openingTheFolderCreatesItFirst() throws {
    let folder = try ScriptFolder()
    defer { folder.remove() }
    let missing = folder.url.appendingPathComponent("scripts")
    let revealed = Box<URL>()
    let creating = Box<Bool>()
    var runner = folder.runner()
    runner.folder = {
      creating.add($0)
      return missing
    }
    runner.reveal = {
      revealed.add($0)
      return true
    }
    try runner.openScriptsFolder()
    var isDirectory: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: missing.path, isDirectory: &isDirectory))
    #expect(isDirectory.boolValue && creating.all == [true] && revealed.all == [missing])
    runner.reveal = { _ in false }
    #expect(throws: InputError.self) { try runner.openScriptsFolder() }
  }

  @Test func theDefaultFolderIsTheApplicationScriptsOne() throws {
    // Only asks where it is. Nothing is created or written.
    let url = try LiveEventActionRunner().folder(false)
    #expect(url.path.contains("/Library/Application Scripts"))
  }

  @Test func aShortcutGoesToTheShortcutRunnerAndABadNameNowhere() async throws {
    let names = Box<String>()
    var runner = LiveEventActionRunner()
    runner.shortcut = { names.add($0) }
    try await runner.run(
      EventAction(event: .holdEnded, kind: .shortcut, name: "Lights off"), arguments: ["x"])
    await #expect(throws: InputError.self) {
      try await runner.run(
        EventAction(event: .holdEnded, kind: .shortcut, name: "a\nb"), arguments: [])
    }
    #expect(names.all == ["Lights off"])
  }

  @Test(arguments: ["Lights off", "a+b", "a&b=c", "#1?", "Büro 灯 👩‍💻", "100%", "/x"])
  func aShortcutURLRoundTripsItsName(name: String) async throws {
    let url = try #require(LiveEventActionRunner.shortcutURL(name))
    #expect(url.scheme == "shortcuts" && url.host == "run-shortcut")
    let query = try #require(url.query(percentEncoded: true))
    #expect(query.hasPrefix("name=") && !query.contains("+") && !query.contains("&"))
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    #expect(items == [URLQueryItem(name: "name", value: name)])
    let opened = Box<URL>()
    try await LiveEventActionRunner.openShortcut(name) { opened.add($0) }
    #expect(opened.all == [url])
  }

  #if !MAS_CHANNEL
    @Test func theShortcutCommandTakesTheNameAfterTheOptionsEnd() async throws {
      let folder = try ScriptFolder()
      defer { folder.remove() }
      let output = folder.url.appendingPathComponent("output")
      try folder.add("fake", "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$(dirname \"$0\")/output\"\n")
      try await LiveEventActionRunner.runShortcutCommand(
        "--help $(x)", executable: folder.url.appendingPathComponent("fake"))
      #expect(try String(contentsOf: output, encoding: .utf8) == "run\n--\n--help $(x)\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func theShortcutCommandSaysWhatWentWrong() async throws {
      let folder = try ScriptFolder()
      defer { folder.remove() }
      try folder.add("says", "#!/bin/sh\necho 'no such shortcut' >&2\nexit 1\n")
      try folder.add("quiet", "#!/bin/sh\nexit 4\n")
      try folder.add("slow", "#!/bin/sh\nexec /bin/sleep 300\n")
      // Only "slow" is meant to hit its deadline, so the others get one no stall can reach.
      for (name, timeout, expected) in [
        ("says", 300.0, "no such shortcut"), ("quiet", 300, "The Shortcut failed (4)."),
        ("slow", 1, "It didn't finish in time and was stopped."),
        ("absent", 300, "macOS couldn't start the shortcuts command."),
      ] {
        let error = await #expect(throws: InputError.self) {
          try await LiveEventActionRunner.runShortcutCommand(
            "x", executable: folder.url.appendingPathComponent(name), timeout: timeout)
        }
        #expect(error?.text == expected)
      }
    }
  #endif
}
