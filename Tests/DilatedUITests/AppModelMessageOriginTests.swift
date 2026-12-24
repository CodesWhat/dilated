import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

/// Messages are localized, so the ones the app later hides or clears are told apart by origin, not by their text.
@MainActor struct AppModelMessageOriginTests {
  private func stateDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  @Test func unreadableSettingsKeepTheirOriginUntilTheMessageIsReplaced() throws {
    let directory = try stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data("broken".utf8).write(to: directory.appendingPathComponent("settings.json"))
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    #expect(model.message?.hasPrefix("Couldn't read settings: ") == true)
    #expect(model.messageOrigin == .settingsLoad)
    model.message = "Something else"
    #expect(model.messageOrigin == nil)
  }

  @Test func restoringTriggersClearsOnlyTheirLoadMessage() throws {
    for replaced in [false, true] {
      let directory = try stateDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      try TriggerStore(directory: directory).save([
        TriggerRule(name: "AC", criteria: [.power(onBattery: false)])
      ])
      try Data("broken".utf8).write(to: directory.appendingPathComponent("triggers-v2.json"))
      let model = AppModel(
        endpoint: .init(stateDirectory: directory), power: { .init() })
      defer { model.shutdown() }
      #expect(model.message?.hasPrefix("Couldn't load triggers: ") == true)
      #expect(model.messageOrigin == .triggerLoad)
      if replaced { model.message = "Something else" }
      try model.restoreTriggerBackup(confirmed: true)
      #expect(model.message == (replaced ? "Something else" : nil))
    }
  }

  @Test func rejectedPresetsAreMarkedAsSuch() throws {
    let directory = try stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    #expect(!model.applyPresets(text: "abc"))
    #expect(model.messageOrigin == .invalidPresets)
    model.clearPresetsError()
    #expect(model.message == nil)
    #expect(model.messageOrigin == nil)
  }
}
