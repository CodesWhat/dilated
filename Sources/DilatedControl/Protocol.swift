import DilatedCore
import Foundation

public enum ControlAction: String, Codable, Sendable {
  case status, start, lease, runner, renew, release, stopAll, toggle
  case leaving, cancelLeaving
  case helperStatus, helperSetup, helperRemove
  case lidPermissionStatus, lidPermissionInstall, lidPermissionRemove
  case prepareUpdate, prepareUninstall
}
public enum AgentPhase: String, Codable, Sendable {
  case working, waiting, finished
}

public struct ControlRequest: Codable, Sendable {
  public var agentPhase: AgentPhase?
  public var action: ControlAction
  public var id: UUID?
  public var label: String
  public var duration: TimeInterval?
  public var until: String?
  public var displayAwake: Bool
  public var lowPowerOverride: Bool
  public var closedLid: Bool
  /// Only read for `prepareUninstall`: also remove the sudo rule, which asks for an admin password.
  public var removeLidPermission: Bool
  /// Only read for `leaving`. Absent means sleep.
  public var leavingAction: LeavingAction?
  public init(
    action: ControlAction, id: UUID? = nil, label: String = "Command line",
    duration: TimeInterval? = nil,
    until: String? = nil, displayAwake: Bool = false, lowPowerOverride: Bool = false,
    closedLid: Bool = false, removeLidPermission: Bool = false,
    leavingAction: LeavingAction? = nil
  ) {
    self.action = action
    self.id = id
    self.label = label
    self.duration = duration
    self.until = until
    self.displayAwake = displayAwake
    self.lowPowerOverride = lowPowerOverride
    self.closedLid = closedLid
    self.removeLidPermission = removeLidPermission
    self.leavingAction = leavingAction
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      action: try values.decode(ControlAction.self, forKey: .action),
      id: try values.decodeIfPresent(UUID.self, forKey: .id),
      label: try values.decodeIfPresent(String.self, forKey: .label) ?? "Command line",
      duration: try values.decodeIfPresent(TimeInterval.self, forKey: .duration),
      until: try values.decodeIfPresent(String.self, forKey: .until),
      displayAwake: try values.decodeIfPresent(Bool.self, forKey: .displayAwake) ?? false,
      lowPowerOverride: try values.decodeIfPresent(Bool.self, forKey: .lowPowerOverride) ?? false,
      closedLid: try values.decodeIfPresent(Bool.self, forKey: .closedLid) ?? false,
      removeLidPermission: try values.decodeIfPresent(Bool.self, forKey: .removeLidPermission)
        ?? false,
      leavingAction: try values.decodeIfPresent(LeavingAction.self, forKey: .leavingAction))
    // A phase a newer command line adds mustn't fail the request, so it reads as none.
    agentPhase = try? values.decodeIfPresent(AgentPhase.self, forKey: .agentPhase)
  }

}
public struct ControlResponse: Codable, Sendable {
  public var leavingPending: Bool?
  /// The armed action, or on `cancelLeaving` the one just cancelled. Older apps leave it out, and
  /// they only ever sleep.
  public var leavingAction: LeavingAction?
  public var ok: Bool
  public var id: UUID?
  public var snapshot: EngineSnapshot?
  public var message: String?
  public var code: String?
  public var helper: HelperState?
  public var helperInstallation: String?
  public var lidPermission: String?
  public var appPID: Int32?
  /// Set on a failed renew when the user released that hold, as opposed to it expiring or the app
  /// restarting. Absent from older apps, which clients read as "lost".
  public var released: Bool?
  /// Set on a failed renew when the app ended that hold for any reason but running out, safety stops
  /// included. Absent from older apps, and after a relaunch unless the user quit on that hold.
  public var stopped: Bool?
  /// Set on a failed renew while the app keeps that hold aside for the user's return, so it isn't
  /// over yet. Absent from older apps.
  public var setAside: Bool?
  public init(
    ok: Bool, id: UUID? = nil, snapshot: EngineSnapshot? = nil, message: String? = nil,
    code: String? = nil, helper: HelperState? = nil, helperInstallation: String? = nil,
    appPID: Int32? = nil, lidPermission: String? = nil, released: Bool? = nil
  ) {
    self.ok = ok
    self.id = id
    self.snapshot = snapshot
    self.message = message
    self.code = code
    self.helper = helper
    self.helperInstallation = helperInstallation
    self.lidPermission = lidPermission
    self.appPID = appPID
    self.released = released
  }
}
public enum ControlOrigin: Sendable {
  case commandLine, url, shortcut
  var source: HoldSource {
    switch self {
    case .commandLine: .cli
    case .url: .url
    case .shortcut: .shortcut
    }
  }
}
public enum ControlRouter {
  public static func handle(
    _ request: ControlRequest, engine: inout WakeEngine, now: Date = Date(),
    origin: ControlOrigin = .commandLine
  )
    -> ControlResponse
  {
    do {
      guard !request.closedLid else {
        throw InputError(String(localized: "Closed-lid requests require the Dilated app."))
      }
      engine.tick(now: now)
      var id: UUID?
      let cancelled = request.action == .cancelLeaving ? engine.leavingAction : nil
      switch request.action {
      case .helperStatus, .helperSetup, .helperRemove, .prepareUpdate, .prepareUninstall:
        throw InputError(String(localized: "Package preparation requires the Dilated app."))
      case .lidPermissionStatus, .lidPermissionInstall, .lidPermissionRemove:
        throw InputError(String(localized: "Closed-lid permission requires the Dilated app."))
      case .status: break
      case .leaving:
        engine.leaveWhenIdle(request.leavingAction ?? .sleep)
      case .cancelLeaving: engine.cancelLeaving()
      case .stopAll: engine.stopAll(now: now)
      case .release:
        if let selected = request.id {
          guard engine.releasableHold(id: selected) else { throw WakeError.holdNotFound }
          engine.stop(id: selected, now: now)
        } else {
          let matches = engine.releasableHolds(label: request.label)
          guard !matches.isEmpty else { throw WakeError.holdNotFound }
          for hold in matches { engine.stop(id: hold.id, now: now) }
        }
      case .renew:
        guard let selected = request.id, let duration = request.duration else {
          throw WakeError.invalidDuration
        }
        try engine.renew(id: selected, duration: duration, now: now)
        id = selected
      case .toggle where !engine.holds.isEmpty: engine.stopAll(now: now)
      case .start, .lease, .runner, .toggle:
        guard request.duration == nil || request.until == nil else {
          throw WakeError.invalidDuration
        }
        let duration =
          try request.until.map { try TimeInput.until($0, now: now).timeIntervalSince(now) }
          ?? request.duration
        let source: HoldSource =
          request.action == .lease
          ? .lease : request.action == .runner ? .runner : origin.source
        id = try engine.start(
          source: source, label: request.label, duration: duration,
          displayAwake: request.displayAwake, lowPowerOverride: request.lowPowerOverride, now: now
        ).id
      }
      var response = ControlResponse(ok: true, id: id, snapshot: engine.snapshot)
      response.leavingAction = engine.leavingAction ?? cancelled
      return response
    } catch {
      let lost = request.action == .renew && (error as? WakeError) == .holdNotFound
      var response = ControlResponse(
        ok: false, snapshot: engine.snapshot, message: error.localizedDescription,
        code: (error as? WakeError)?.rawValue ?? "invalidRequest",
        released: lost && request.id.map { engine.wasReleased(id: $0, now: now) } == true
          ? true : nil)
      if lost, request.id.map({ engine.wasStopped(id: $0) }) == true { response.stopped = true }
      if request.action == .renew, request.id.map({ engine.isSetAside(id: $0, now: now) }) == true {
        response.setAside = true
      }
      return response
    }
  }
}

public struct InputError: LocalizedError {
  public let text: String
  public init(_ text: String) { self.text = text }
  public var errorDescription: String? { text }

  /// Text only the `dilated` command line can show. Scripts read it, so it isn't localized.
  static func commandLine(_ text: String) -> InputError { InputError(text) }
}

public struct CLIInput {
  public var request: ControlRequest?
  public var command: [String] = []
  public var json = false
  public var assertions = false
  public var help = false
  public var packageCheck = false
  public var agent: AgentCommand?

  public static func parse(_ arguments: [String]) throws -> CLIInput {
    guard let verb = arguments.first, !["--help", "-h", "help"].contains(verb) else {
      return CLIInput(help: true)
    }
    if verb == "agent" {
      return CLIInput(agent: try AgentCommand.parse(arguments))
    }
    if verb == "package-check" {
      guard arguments.count == 1 else { throw InputError.commandLine("Use dilated package-check.") }
      return CLIInput(packageCheck: true)
    }
    if verb == "leaving" {
      return try parseLeaving(Array(arguments.dropFirst()))
    }
    if ["prepare-update", "prepare-uninstall"].contains(verb) {
      let flags = Array(arguments.dropFirst())
      let allowed: Set<String> =
        verb == "prepare-uninstall" ? ["--json", "--remove-lid-permission"] : ["--json"]
      guard Set(flags).count == flags.count, flags.allSatisfy(allowed.contains) else {
        throw InputError.commandLine(
          verb == "prepare-uninstall"
            ? "Use dilated prepare-uninstall [--remove-lid-permission] [--json]."
            : "Use dilated prepare-update [--json].")
      }
      return CLIInput(
        request: .init(
          action: verb == "prepare-update" ? .prepareUpdate : .prepareUninstall,
          removeLidPermission: flags.contains("--remove-lid-permission")),
        json: flags.contains("--json"))
    }
    if verb == "lid-permission" {
      let actions: [String: ControlAction] = [
        "status": .lidPermissionStatus, "install": .lidPermissionInstall,
        "remove": .lidPermissionRemove,
      ]
      guard arguments.count >= 2, let action = actions[arguments[1]],
        arguments.count == 2 || (arguments.count == 3 && arguments[2] == "--json")
      else {
        throw InputError.commandLine("Use dilated lid-permission status|install|remove [--json].")
      }
      return CLIInput(request: .init(action: action), json: arguments.count == 3)
    }
    if verb == "helper" {
      let actions: [String: ControlAction] = [
        "status": .helperStatus, "setup": .helperSetup, "remove": .helperRemove,
      ]
      guard arguments.count >= 2, let action = actions[arguments[1]],
        arguments.count == 2 || (arguments.count == 3 && arguments[2] == "--json")
      else {
        throw InputError.commandLine(
          "dilated helper is deprecated. Use dilated lid-permission status|install|remove [--json]."
        )
      }
      return CLIInput(request: .init(action: action), json: arguments.count == 3)
    }
    let actions: [String: ControlAction] = [
      "status": .status, "on": .start, "off": .stopAll,
      "hold": .lease, "release": .release, "run": .runner,
    ]
    guard let action = actions[verb] else {
      throw InputError.commandLine("Unknown command: \(verb). Use dilated --help.")
    }
    var request = ControlRequest(action: action)
    var result = CLIInput()
    var seen: Set<String> = []
    var index = 1
    let allowed: Set<String> =
      switch verb {
      case "status": ["--json", "--assertions"]
      case "on":
        [
          "--for", "--until", "--label", "--display-awake", "--display-sleep",
          "--override-low-power", "--lid", "--json",
        ]
      case "off", "release": ["--id", "--label", "--json"]
      case "hold":
        [
          "--id", "--ttl", "--for", "--label", "--display-awake", "--display-sleep",
          "--override-low-power",
          "--lid", "--json",
        ]
      case "run":
        [
          "--label", "--display-awake", "--display-sleep", "--override-low-power", "--lid",
          "--json",
        ]
      default: []
      }
    while index < arguments.count {
      let flag = arguments[index]
      if flag == "--", verb == "run" {
        result.command = Array(arguments.dropFirst(index + 1))
        break
      }
      guard allowed.contains(flag), seen.insert(flag).inserted else {
        throw InputError.commandLine("Unknown or repeated option: \(flag)")
      }
      index += 1
      switch flag {
      case "--json": result.json = true
      case "--assertions": result.assertions = true
      case "--display-awake": request.displayAwake = true
      case "--display-sleep": request.displayAwake = false
      case "--override-low-power": request.lowPowerOverride = true
      case "--lid": request.closedLid = true
      default:
        guard index < arguments.count else {
          throw InputError.commandLine("Missing value for \(flag).")
        }
        let value = arguments[index]
        index += 1
        switch flag {
        case "--for", "--ttl": request.duration = try TimeInput.sessionDuration(value)
        case "--until":
          _ = try TimeInput.until(value)
          request.until = value
        case "--label":
          guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw InputError.commandLine("Label can't be empty.")
          }
          request.label = value
        case "--id":
          guard let id = UUID(uuidString: value) else {
            throw InputError.commandLine("Hold ID must be a UUID.")
          }
          request.id = id
        default: break
        }
      }
    }
    guard request.duration == nil || request.until == nil,
      !(seen.contains("--for") && seen.contains("--ttl")),
      !(seen.contains("--display-awake") && seen.contains("--display-sleep"))
    else {
      throw InputError.commandLine("Choose one duration and one display option.")
    }
    if verb == "hold" {
      guard request.duration != nil else {
        throw InputError.commandLine("hold requires --ttl or --for, for example --ttl 10m.")
      }
      if request.id != nil { request.action = .renew }
      if request.id != nil && request.closedLid {
        throw InputError.commandLine(
          "Renewals can't enable closed lid. Start a new hold or use the menu.")
      }
    }
    if verb == "off", request.id != nil || seen.contains("--label") { request.action = .release }
    if verb == "release", request.id == nil && !seen.contains("--label") {
      throw InputError.commandLine("release requires --id or --label.")
    }
    if verb == "run", result.command.isEmpty {
      throw InputError.commandLine("Use dilated run -- command arguments.")
    }
    result.request = request
    return result
  }

  private static func parseLeaving(_ arguments: [String]) throws -> CLIInput {
    var flags = arguments
    var chosen: LeavingAction?
    if let index = flags.firstIndex(of: "--action") {
      guard index + 1 < flags.count, let value = LeavingAction(rawValue: flags[index + 1])
      else {
        let names = LeavingAction.allCases.map(\.rawValue)
        throw InputError.commandLine(
          "Choose --action \(names.dropLast().joined(separator: ", ")) or \(names.last!).")
      }
      chosen = value
      flags.removeSubrange(index...(index + 1))
    }
    guard Set(flags).count == flags.count,
      flags.allSatisfy({ ["--cancel", "--json"].contains($0) })
    else {
      let names = LeavingAction.allCases.map(\.rawValue).joined(separator: "|")
      throw InputError.commandLine("Use dilated leaving [--action \(names)] [--cancel] [--json].")
    }
    let cancel = flags.contains("--cancel")
    guard !cancel || chosen == nil else {
      throw InputError.commandLine("--cancel doesn't take --action.")
    }
    return CLIInput(
      request: .init(action: cancel ? .cancelLeaving : .leaving, leavingAction: chosen),
      json: flags.contains("--json"))
  }
}

public enum URLInput {
  public static func parse(_ url: URL) throws -> ControlRequest {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme == "dilated", let host = components.host,
      ["awake", "stop", "toggle"].contains(host),
      components.path.isEmpty, components.fragment == nil, components.user == nil,
      components.port == nil
    else {
      throw InputError(
        String(localized: "Use dilated://awake, dilated://stop or dilated://toggle."))
    }
    let items = components.queryItems ?? []
    var values: [String: String] = [:]
    for item in items {
      guard ["for", "until", "display", "lid"].contains(item.name), values[item.name] == nil,
        let value = item.value
      else {
        throw InputError(String(localized: "Unsupported or repeated URL option."))
      }
      values[item.name] = value
    }
    guard values["for"] == nil || values["until"] == nil,
      host != "stop" || values.isEmpty
    else { throw InputError(String(localized: "Conflicting URL options.")) }
    if let display = values["display"], !["allow", "prevent"].contains(display) {
      throw InputError(String(localized: "display must be allow or prevent."))
    }
    if let lid = values["lid"], !["open", "closed"].contains(lid) {
      throw InputError(String(localized: "lid must be open or closed."))
    }
    let duration = try values["for"].map(TimeInput.duration)
    if let until = values["until"] { _ = try TimeInput.until(until) }
    return ControlRequest(
      action: host == "stop" ? .stopAll : host == "toggle" ? .toggle : .start,
      label: "Automation link", duration: duration, until: values["until"],
      displayAwake: values["display"] == "prevent", closedLid: values["lid"] == "closed")
  }
}
