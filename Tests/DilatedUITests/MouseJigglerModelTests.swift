#if !MAS_CHANNEL
  import DilatedControl
  import DilatedCore
  import Foundation
  import Testing

  @testable import DilatedUI

  @MainActor struct MouseJigglerModelTests {
    private final class Quiet: AssertionControlling {
      var activeTypes: Set<String> { [] }
      func synchronize(holds: [Hold], now: Date) throws {}
      func releaseAll() {}
    }

    @Test func onlyExplicitOptInDuringAHoldCanRequestAccess() {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let model = AppModel(
        endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: Quiet())
      defer {
        model.shutdown()
        try? FileManager.default.removeItem(at: directory)
      }
      var requests = 0
      model.mouseJiggler = MouseJiggler(
        hasPermission: { false },
        requestPermission: {
          requests += 1
          return false
        })
      model.setMouseJiggler(true)
      model.start(duration: 120)
      model.tick()
      #expect(requests == 0)
      model.setMouseJiggler(true)
      #expect(requests == 1)
      #expect(!model.mouseJigglerEnabled)
      #expect(model.message?.contains("Accessibility") == true)
    }

    @Test func jigglerStopsWithSessionAndDoesNotRearm() throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let model = AppModel(
        endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: Quiet())
      defer {
        model.shutdown()
        try? FileManager.default.removeItem(at: directory)
      }
      model.mouseJiggler = MouseJiggler(
        hasPermission: { true }, idleSeconds: { 0 }, cursor: { nil })
      model.start(duration: 120)
      let first = try #require(model.engine.holds.first)
      model.start(duration: 300)
      model.setMouseJiggler(true)
      model.stop(id: first.id)
      #expect(model.mouseJigglerEnabled)
      for event in [SystemTransition.screenLock, .sleep, .userSwitch] {
        model.setMouseJiggler(true)
        #expect(model.mouseJigglerEnabled)
        model.handleSystemTransition(event)
        #expect(!model.mouseJigglerEnabled)
      }
      model.setMouseJiggler(true)
      model.stopAll()
      #expect(!model.mouseJigglerEnabled)
      model.start(duration: 120)
      #expect(!model.mouseJigglerEnabled)
      model.setMouseJiggler(true)
      model.shutdown()
      #expect(!model.mouseJigglerEnabled)
    }
  }
#endif
