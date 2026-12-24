import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

/// The control errors the app shows go through the string catalog. A test process has no catalog
/// and gets the keys, so these pin the English and the codes scripts read.
struct ControlLocalizedCopyTests {
  private func message(_ body: () throws -> Void) -> String? {
    do { try body() } catch { return error.localizedDescription }
    return nil
  }

  @Test func automationLinkErrorsKeepTheirText() {
    let cases = [
      ("dilated://sleep", "Use dilated://awake, dilated://stop or dilated://toggle."),
      ("dilated://awake?shape=round", "Unsupported or repeated URL option."),
      ("dilated://stop?for=1h", "Conflicting URL options."),
      ("dilated://awake?display=dim", "display must be allow or prevent."),
      ("dilated://awake?lid=ajar", "lid must be open or closed."),
    ]
    for (link, expected) in cases {
      #expect(message { _ = try URLInput.parse(URL(string: link)!) } == expected, "\(link)")
    }
  }

  @Test func routerRefusalsKeepTheirTextAndCodes() {
    var engine = WakeEngine()
    func reply(_ request: ControlRequest) -> [String?] {
      let response = ControlRouter.handle(request, engine: &engine)
      return [response.message, response.code]
    }
    #expect(
      reply(.init(action: .start, closedLid: true))
        == ["Closed-lid requests require the Dilated app.", "invalidRequest"])
    #expect(
      reply(.init(action: .prepareUpdate))
        == ["Package preparation requires the Dilated app.", "invalidRequest"])
    #expect(
      reply(.init(action: .lidPermissionStatus))
        == ["Closed-lid permission requires the Dilated app.", "invalidRequest"])
    #expect(
      reply(.init(action: .release, id: UUID()))
        == ["That hold has ended or doesn't exist.", "holdNotFound"])
  }

  @Test func hookAndPluginInstallErrorsKeepTheirText() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "control-copy-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let settings = directory.appendingPathComponent("settings.json")
    let executable = URL(fileURLWithPath: "/Applications/Dilated.app/Contents/MacOS/dilated")
    func install(_ text: String, tool: AgentHookTool = .claude) throws -> String? {
      try Data(text.utf8).write(to: settings)
      return message {
        try AgentHookInstallation(settingsURL: settings, executable: executable, tool: tool)
          .install()
      }
    }
    #expect(
      try install("[]") == "Claude Code settings must be a JSON object. The file wasn't changed.")
    #expect(try install(#"{"hooks":[]}"#) == "Claude Code hooks must be an object.")
    #expect(
      try install(#"{"hooks":{"Stop":1}}"#)
        == "Claude Code hook entries must contain an array of handlers.")
    #expect(
      try install(#"{"version":2}"#, tool: .cursor)
        == "Cursor hook configuration must use version 1.")
    #expect(
      try install(#"{"disableAllHooks":true}"#)
        == "Claude Code settings disable Dilated hooks. Enable them there, then repair.")

    let file = directory.appendingPathComponent("dilated.js")
    try Data("// someone else's\n".utf8).write(to: file)
    let plugin = OpenCodePluginInstallation(file: file, executable: executable)
    #expect(
      message { try plugin.install() }
        == "A different plugin already uses this path. It wasn't changed.")
    #expect(
      message { try plugin.remove() } == "This file isn't Dilated's plugin. It wasn't removed.")
  }

  @Test func socketErrorsTheAppShowsKeepTheirText() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "cc-\(UUID().uuidString.prefix(8))")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    #expect(
      message { try SocketEndpoint.validateDirectory(directory) }
        == "Control directory must be owned by this user with permissions 0700.")
    let server = try LocalSocketServer(endpoint: .init(stateDirectory: directory)) { _ in
      .init(ok: true)
    }
    defer { server.stop() }
    #expect(
      message {
        _ = try LocalSocketServer(endpoint: .init(stateDirectory: directory)) { _ in
          .init(ok: true)
        }
      } == "Dilated is already running for this state directory.")
  }
}
