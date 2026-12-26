import DilatedControl
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct ControlServerStartupTests {
  private func stateDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "dilated-control-server-\(UUID().uuidString)")
  }

  @Test func startupCreatesAControlServer() throws {
    let directory = stateDirectory()
    let endpoint = SocketEndpoint(stateDirectory: directory)
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: endpoint.directory)
    }
    let server = try ApplicationDelegate.makeControlServer(endpoint: endpoint) { _ in
      ControlResponse(ok: true)
    }
    server.stop()
  }
}
