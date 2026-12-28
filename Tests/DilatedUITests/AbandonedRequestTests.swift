import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

/// A request whose client gives up while the app is busy, over the real socket.
@MainActor struct AbandonedRequestTests {
  @Test(arguments: [ControlAction.lease, .runner, .start])
  func theAppStartsNothingForAHookThatHasGivenUp(_ action: ControlAction) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, closedLid: inertClosedLid(),
      helperMigration: inertMigration(directory), closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    let endpoint = model.endpoint
    let gate = AsyncStream<Void>.makeStream()
    let answers = AsyncStream<ControlResponse>.makeStream()
    let server = try LocalSocketServer(endpoint: endpoint) { request in
      // Only the first: a release the server sends afterwards mustn't wait.
      if request.action != .release { for await _ in gate.stream { break } }
      let response = await model.control(request)
      if request.action != .release { answers.continuation.yield(response) }
      return response
    }
    defer { server.stop() }
    defer { gate.continuation.finish() }
    let gaveUp = await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        let reply = try? LocalSocketClient.send(
          ControlRequest(action: action, duration: 600), to: endpoint, receiveSeconds: 1)
        continuation.resume(returning: reply == nil)
      }
    }
    #expect(gaveUp)
    gate.continuation.yield()
    var answer: ControlResponse?
    for await response in answers.stream {
      answer = response
      break
    }
    // A person's `start` may be sent without waiting, so it still happens.
    let starts = action == .start
    #expect(answer?.ok == starts)
    #expect(model.engine.holds.count == (starts ? 1 : 0))
    #expect(model.history.active.count == (starts ? 1 : 0))
    #expect(model.history.records.isEmpty)
  }
}
