import DilatedCore
import Foundation
import Testing

private struct Saved: Decodable {
  var actions: [EventAction]
  enum CodingKeys: String, CodingKey { case actions }
  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    actions = EventAction.saved(in: values, forKey: .actions)
  }
}

private func decode(_ json: String) throws -> [EventAction] {
  try JSONDecoder().decode(Saved.self, from: Data(json.utf8)).actions
}

private func action(_ kind: EventAction.Kind, _ name: String) -> EventAction {
  EventAction(event: .holdStarted, kind: kind, name: name)
}

struct EventActionTests {
  @Test func rawValuesAreTheOnesScriptsSee() {
    #expect(
      EventAction.Event.allCases.map(\.rawValue) == [
        "hold-started", "hold-ended", "closed-lid-stopped", "agent-finished",
      ])
    #expect(EventAction.Event.allCases.allSatisfy { !$0.title.isEmpty })
    #expect(EventAction.Kind.allCases.map(\.title) == ["Run a Shortcut", "Run a script"])
  }

  @Test(arguments: EventAction.Kind.allCases)
  func namesNeedOneToTwoHundredCharactersAndNoControls(kind: EventAction.Kind) {
    #expect(action(kind, "Lights off").validationMessage == nil)
    #expect(action(kind, String(repeating: "a", count: 200)).validationMessage == nil)
    for name in ["", "   ", String(repeating: "a", count: 201), "a\nb", "a\u{0}b", "a\t"] {
      #expect(action(kind, name).validationMessage != nil, "\(name.debugDescription)")
    }
    // A joined emoji is made of format characters, not control ones.
    #expect(action(kind, "👩\u{200D}💻 work").validationMessage == nil)
  }

  @Test func onlyScriptsAreHeldToFileNameRules() {
    for name in ["a/b", "../x", ".hidden", "..", "dilated-power", "Dilated-POWER"] {
      #expect(action(.script, name).validationMessage != nil, "\(name)")
      #expect(action(.shortcut, name).validationMessage == nil, "\(name)")
    }
    #expect(action(.script, "dilated-power.sh").validationMessage == nil)
  }

  @Test func aListIsLimitedAndItsIDsAreUnique() {
    let one = action(.shortcut, "A")
    #expect(EventAction.validationMessage(for: [one]) == nil)
    #expect(EventAction.validationMessage(for: [one, one]) != nil)
    #expect(EventAction.validationMessage(for: [action(.shortcut, "")]) != nil)
    let many = (0...EventAction.limit).map { _ in action(.shortcut, "A") }
    #expect(EventAction.validationMessage(for: many) != nil)
    #expect(EventAction.validationMessage(for: Array(many.dropLast())) == nil)
  }

  @Test func oneBadEntryDoesNotTakeTheOthers() throws {
    let good = action(.script, "notify")
    let other = action(.shortcut, "Lights")
    let encoded = String(decoding: try JSONEncoder().encode([good, other]), as: UTF8.self)
    let entries = String(encoded.dropFirst().dropLast())
    let bad = [
      "null", "3", "{}", #"{"id":"nope"}"#,
      #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","event":"later","kind":"script","name":"x"}"#,
      #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","event":"hold-ended","kind":"script","name":"/bin/sh"}"#,
    ].joined(separator: ",")
    #expect(try decode("{\"actions\":[\(bad),\(entries),\(entries)]}") == [good, other])
    #expect(try decode("{}").isEmpty)
    #expect(try decode(#"{"actions":"nope"}"#).isEmpty)
    #expect(try decode(#"{"actions":null}"#).isEmpty)
  }

  @Test func decodingKeepsTheFirstTwenty() throws {
    let many = (0..<25).map { action(.shortcut, "A\($0)") }
    let json = String(decoding: try JSONEncoder().encode(many), as: UTF8.self)
    #expect(try decode("{\"actions\":\(json)}") == Array(many.prefix(20)))
  }
}

#if MAS_CHANNEL
  struct MASChannelEventOfferTests {
    @Test func theAppStoreEditionOffersNeitherLockNorAgentEvents() {
      #expect(LeavingAction.offered == [.sleep, .displayOff, .screenSaver])
      #expect(EventAction.Event.offered == [.holdStarted, .holdEnded, .closedLidStopped])
    }
  }
#else
  struct EventOfferTests {
    @Test func theDirectDownloadOffersEverything() {
      #expect(LeavingAction.offered == LeavingAction.allCases)
      #expect(EventAction.Event.offered == EventAction.Event.allCases)
    }
  }
#endif
