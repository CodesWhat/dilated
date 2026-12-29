import Foundation
import Testing

@testable import DilatedControl

struct ReadOnlyHookInstallTests {
  private let message = "Move Dilated to Applications and open it from there first."

  @Test func theVolumeCheckReadsTheMount() {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temporary) }
    #expect(!ReadOnlyVolume.contains(temporary))
    #expect(FileManager.default.createFile(atPath: temporary.path, contents: Data()))
    #expect(!ReadOnlyVolume.contains(temporary))
    // The sealed system volume is mounted read-only.
    #expect(ReadOnlyVolume.contains(URL(fileURLWithPath: "/bin/ls")))
  }

  @Test(arguments: [AgentHookTool.claude, .codex, .antigravity, .grok])
  func hooksAreNotInstalledFromAReadOnlyVolume(_ tool: AgentHookTool) throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    var installation = AgentHookInstallation(
      settingsURL: directory.appendingPathComponent("config/settings.json"),
      executable: directory.appendingPathComponent("dilated"), tool: tool)
    installation.isOnReadOnlyVolume = { _ in true }
    let error = #expect(throws: (any Error).self) { try installation.install() }
    #expect(error?.localizedDescription == message)
    #expect(try contents(of: directory).isEmpty)
  }

  @Test func repairFromAReadOnlyVolumeChangesNothingAndRemovalStillWorks() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = directory.appendingPathComponent("settings.json")
    try Data(#"{"model":"mine"}"#.utf8).write(to: settings)
    try AgentHookInstallation(
      settingsURL: settings, executable: directory.appendingPathComponent("old")
    ).install()
    let before = try contents(of: directory)
    var moved = AgentHookInstallation(
      settingsURL: settings, executable: directory.appendingPathComponent("image/dilated"))
    moved.isOnReadOnlyVolume = { _ in true }
    #expect(try moved.health() == .drifted)
    #expect(throws: (any Error).self) { try moved.install() }
    #expect(try contents(of: directory) == before)
    try moved.remove()
    #expect(try moved.health() == .missing)
  }

  @Test func openCodePluginIsNotInstalledFromAReadOnlyVolume() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    var installation = OpenCodePluginInstallation(
      file: directory.appendingPathComponent("plugins/dilated.js"),
      executable: directory.appendingPathComponent("dilated"))
    installation.isOnReadOnlyVolume = { _ in true }
    let error = #expect(throws: (any Error).self) { try installation.install() }
    #expect(error?.localizedDescription == message)
    #expect(try contents(of: directory).isEmpty)
  }

  @Test func openCodeRepairFromAReadOnlyVolumeChangesNothingAndRemovalStillWorks() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("dilated.js")
    try OpenCodePluginInstallation(
      file: file, executable: directory.appendingPathComponent("old")
    ).install()
    let before = try contents(of: directory)
    var moved = OpenCodePluginInstallation(
      file: file, executable: directory.appendingPathComponent("image/dilated"))
    moved.isOnReadOnlyVolume = { _ in true }
    #expect(try moved.health() == .drifted)
    #expect(throws: (any Error).self) { try moved.install() }
    #expect(try contents(of: directory) == before)
    try moved.remove()
    #expect(try moved.health() == .missing)
  }

  private func folder() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  /// Every file and folder underneath, with each file's bytes.
  private func contents(of directory: URL) throws -> [String: Data] {
    var found: [String: Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: directory.path) {
      found[path] = FileManager.default.contents(atPath: directory.path + "/" + path) ?? Data()
    }
    return found
  }
}
