import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

struct HeatStopRunTests {
  @Test func standaloneRunReadsTheHeatStop() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(!(try RunSafetySettings.read(from: file)).heatStop)
    try Data("{}".utf8).write(to: file)
    #expect(!(try RunSafetySettings.read(from: file)).heatStop)
    try Data(#"{"heatStop":true}"#.utf8).write(to: file)
    let settings = try RunSafetySettings.read(from: file)
    #expect(settings == RunSafetySettings(heatStop: true))
    var engine = settings.engine(power: .init(thermal: .serious))
    #expect(throws: WakeError.tooHot) { try engine.start(source: .manual, label: "Run") }
  }

  @Test func theControlResponseNamesTheHeatStop() {
    var engine = WakeEngine(power: .init(thermal: .critical), heatStop: true)
    let response = ControlRouter.handle(.init(action: .start, duration: 60), engine: &engine)
    #expect(!response.ok && response.code == "tooHot")
    #expect(response.message == WakeError.tooHot.localizedDescription)
  }
}
