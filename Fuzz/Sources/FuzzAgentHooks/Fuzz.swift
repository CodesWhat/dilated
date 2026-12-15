import DilatedControl
import DilatedCore
import Foundation
import FuzzSupport

// Entry points: AgentHookInput.command(data:pid:tool:), which parses the JSON an agent
// pipes to its hook on stdin, and AgentHookInstallation, which reads and rewrites the
// user's agent settings file. The first byte picks the agent (mod 3: Claude Code, Codex,
// OpenCode) and bit 2 picks the entry point: clear runs the settings file install and
// remove over the rest of the input, set parses the rest as hook input.
private let tools = AgentHookTool.allCases
private let executable = URL(fileURLWithPath: "/Applications/Dilated.app/Contents/MacOS/dilated")

private func fuzzHookInput(_ body: Data, tool: AgentHookTool) {
  guard let command = try? AgentHookInput.command(data: body, pid: 4242, tool: tool) else {
    return
  }
  require(body.count <= 1_048_576, "hook input over the 1 MiB cap was accepted")
  require(
    (try? AgentCommand.validate(agent: command.agent, run: command.run)) != nil,
    "hook input produced a command that fails its own validation")
  require(command.agent == tool.rawValue, "hook input changed the agent")
  require(command.decidedByHook, "hook input was not marked as decided by the hook")
  require(
    command.pid == (command.verb == .end ? nil : 4242),
    "hook input attached the wrong pid for its verb"
  )
}

private func fuzzSettings(_ body: Data, tool: AgentHookTool) {
  let directory = Scratch.fresh(named: "hooks")
  Scratch.write(body, named: "settings.json", in: directory)
  let file = directory.appendingPathComponent("settings.json")
  let installation = AgentHookInstallation(settingsURL: file, executable: executable, tool: tool)
  _ = try? installation.health()

  do {
    try installation.install()
  } catch {
    // A rejected settings file must be left exactly as it was.
    require((try? Data(contentsOf: file)) == body, "a failed install changed the settings file")
    return
  }
  require(
    (try? installation.health()) == .installed, "health isn't installed right after install")
  guard let installed = try? Data(contentsOf: file) else {
    invariantFailed("install left no readable settings file")
  }
  do {
    try installation.install()
  } catch {
    invariantFailed("installing over a healthy installation failed: \(error)")
  }
  require((try? Data(contentsOf: file)) == installed, "a second install rewrote the settings")

  do {
    try installation.remove()
  } catch {
    invariantFailed("remove failed on a file install had just written: \(error)")
  }
  require((try? installation.health()) == .missing, "health isn't missing right after remove")
  do {
    try installation.remove()
  } catch {
    invariantFailed("a second remove failed: \(error)")
  }
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let input = fuzzData(bytes, count)
  guard let mode = input.first else { return 0 }
  let body = Data(input.dropFirst())
  let tool = tools[Int(mode % 3)]
  if mode & 4 != 0 { fuzzHookInput(body, tool: tool) } else { fuzzSettings(body, tool: tool) }
  return 0
}
