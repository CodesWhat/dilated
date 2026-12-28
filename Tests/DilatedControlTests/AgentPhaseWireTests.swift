import Foundation
import Testing

@testable import DilatedControl
@testable import DilatedCore

@Suite struct AgentPhaseWireTests {
  @Test(arguments: [AgentPhase.working, .waiting, .finished])
  func theAgentPhaseSurvivesTheSocket(_ phase: AgentPhase) throws {
    var request = ControlRequest(action: .renew, id: UUID())
    request.agentPhase = phase
    let decoded = try WireJSON.decode(ControlRequest.self, from: WireJSON.encode(request))
    #expect(decoded.agentPhase == phase)
  }

  /// A newer command line may report a phase this app doesn't know.
  @Test(arguments: [#""thinking""#, "7", "null"])
  func anUnknownAgentPhaseIsIgnored(_ value: String) throws {
    let data = Data(#"{"action":"renew","agentPhase":\#(value)}"#.utf8)
    let request = try WireJSON.decode(ControlRequest.self, from: data)
    #expect(request.action == .renew && request.agentPhase == nil)
  }

  @Test func everyRequestPropertySurvivesTheSocket() throws {
    var request = ControlRequest(
      action: .lease, id: UUID(), label: "build", duration: 90, until: "17:00", displayAwake: true,
      lowPowerOverride: true, closedLid: true, removeLidPermission: true, leavingAction: .lock)
    request.agentPhase = .waiting
    try expectEveryProperty(of: request, survivesAndDiffersFrom: ControlRequest(action: .status))
  }

  @Test func everyResponsePropertySurvivesTheSocket() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var engine = WakeEngine()
    let hold = try engine.start(source: .lease, label: "build", duration: 90, now: now)
    var response = ControlResponse(
      ok: true, id: hold.id, snapshot: engine.snapshot, message: "message", code: "code",
      helper: HelperState(
        protocolVersion: 1, buildIdentity: "build", generation: UUID(), ready: true, phase: .on,
        enabled: true,
        readback: ClosedLidReadback(effectiveDisabled: true, storedDisabled: true),
        environment: .init(powerSource: .ac, thermal: .nominal, lidClosed: false)),
      helperInstallation: "installed", appPID: 7, lidPermission: "ready", released: true)
    response.leavingPending = true
    response.leavingAction = .lock
    response.stopped = true
    response.setAside = true
    try expectEveryProperty(of: response, survivesAndDiffersFrom: ControlResponse(ok: false))
  }

  /// A property added later and left out of a decoder, or left unset here, fails.
  private func expectEveryProperty<Value: Codable>(
    of value: Value, survivesAndDiffersFrom plain: Value
  ) throws {
    let decoded = try WireJSON.decode(Value.self, from: WireJSON.encode(value))
    let after = properties(decoded)
    let untouched = properties(plain)
    for (name, sent) in properties(value) {
      #expect(sent != untouched[name], "\(name) needs a value other than its default")
      #expect(after[name] == sent, "\(name)")
    }
  }

  private func properties<Value>(_ value: Value) -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: Mirror(reflecting: value).children.map {
        ($0.label ?? "", String(describing: $0.value))
      })
  }
}
