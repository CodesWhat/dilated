import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct HoldNameTests {
  private static let builtIns: [(label: String, source: HoldSource, key: String)] = [
    ("Keep awake", .manual, "Keep awake"),
    ("Manual timer", .manual, "Manual timer"),
    ("Widget", .manual, "Widget"),
    ("Control Center", .manual, "Control Center"),
    ("At launch", .cli, "At launch"),
    ("After wake", .cli, "After wake"),
    ("Command line", .cli, "Command line"),
    ("Command line", .lease, "Command line"),
    ("Command line", .runner, "Command line"),
    ("Automation link", .url, "Automation link"),
    ("Shortcut", .shortcut, "Shortcut"),
    ("AppleScript", .appleScript, "AppleScript"),
    ("While Final Cut Pro runs", .manual, "While %@ runs"),
    ("Download: 100% %@ runs.zip", .manual, "Download: %@"),
    (AgentCommand.hookLabel(for: "claude"), .lease, "Agent %@ · decided by: hook"),
  ]

  private func catalog() throws -> [String: Any] {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../packaging/Localizable.xcstrings").standardized
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
    return try #require(json?["strings"] as? [String: Any])
  }

  @Test func everyBuiltInHasACatalogEntryAndKeepsItsEnglish() throws {
    let strings = try catalog()
    for builtIn in Self.builtIns {
      let resource = try #require(HoldName.resource(builtIn.label, source: builtIn.source))
      #expect(resource.key == builtIn.key)
      let entry = strings[resource.key] as? [String: Any]
      #expect((entry?["localizations"] as? [String: Any])?["de"] != nil, "\(resource.key)")
      #expect(HoldName.display(builtIn.label, source: builtIn.source) == builtIn.label)
      // The sleep and wake log saves no source.
      #expect(HoldName.resource(builtIn.label, source: nil)?.key == builtIn.key)
    }
  }

  @Test func userLabelsAndRuleNamesComeBackUnchanged() {
    let others: [(String, HoldSource?)] = [
      ("Nightly build", .cli), ("Nightly build", nil), ("While  runs", .manual),
      ("Download: ", .manual), ("Agent claude", .lease),
      ("Manual timer", .cli), ("Keep awake", .trigger), ("At launch", .trigger),
      ("While Xcode runs", .cli), ("Download: a.zip", .trigger), ("Shortcut", .cli),
      ("Automation link", .cli), ("AppleScript", .cli), ("Command line", .trigger),
      (AgentCommand.hookLabel(for: "claude"), .cli),
    ]
    for (label, source) in others {
      #expect(HoldName.resource(label, source: source) == nil, "\(label)")
      #expect(HoldName.display(label, source: source) == label)
    }
  }

  @Test func savedStateKeepsTheEnglishLabel() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, closedLid: inertClosedLid())
    defer { model.shutdown() }
    model.start(duration: 120)
    let hold = try #require(model.engine.holds.first)
    #expect(hold.label == "Manual timer")
    #expect(hold.displayLabel == "Manual timer")
    #expect(try StateStore(directory: directory).load().holds.map(\.label) == ["Manual timer"])
    #expect(model.history.active.map(\.label) == ["Manual timer"])
  }
}
