import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

struct RunSafetySettingsTests {
  private func settingsFile(_ object: [String: Any]?) throws -> (URL, URL) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("settings.json")
    if let object { try JSONSerialization.data(withJSONObject: object).write(to: file) }
    return (directory, file)
  }

  @Test func floorThatAlsoAppliesOnACRefusesTheLocalHoldBelowIt() throws {
    let (directory, file) = try settingsFile(["batteryFloor": 50, "batteryFloorIgnoresAC": false])
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try RunSafetySettings.read(from: file)
    #expect(settings.batteryFloor == 50 && !settings.batteryFloorIgnoresAC)
    var engine = settings.engine(power: PowerState(onBattery: false, batteryPercent: 30))
    #expect(throws: WakeError.lowBattery) {
      try engine.start(source: .manual, label: "build")
    }
  }

  @Test func floorIgnoredOnACStillLetsTheLocalHoldStartOnTheAdapter() throws {
    let (directory, file) = try settingsFile(["batteryFloor": 50])
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try RunSafetySettings.read(from: file)
    #expect(settings.batteryFloorIgnoresAC)
    var onAC = settings.engine(power: PowerState(onBattery: false, batteryPercent: 30))
    _ = try onAC.start(source: .manual, label: "build")
    var onBattery = settings.engine(power: PowerState(onBattery: true, batteryPercent: 30))
    #expect(throws: WakeError.lowBattery) {
      try onBattery.start(source: .manual, label: "build")
    }
  }

  @Test func missingFileMeansDefaultsAndMalformedFileThrows() throws {
    let (directory, file) = try settingsFile(nil)
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(try RunSafetySettings.read(from: file) == RunSafetySettings())
    try Data("broken".utf8).write(to: file)
    #expect(throws: (any Error).self) { try RunSafetySettings.read(from: file) }
  }

  @Test func floorIsClampedAndLowPowerOverrideIsRead() throws {
    let (directory, file) = try settingsFile(["batteryFloor": 5, "overrideLowPower": true])
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try RunSafetySettings.read(from: file)
    #expect(settings.batteryFloor == 10 && settings.overrideLowPower)
  }
}
