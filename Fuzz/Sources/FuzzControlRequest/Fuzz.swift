import DilatedControl
import DilatedCore
import Foundation
import FuzzSupport

// Entry point: WireJSON.decode(ControlRequest.self, from:), which the control socket
// server runs on each client line, then ControlRouter.handle on whatever decoded.
private let now = Date(timeIntervalSince1970: 1_797_249_600)

private func sameRequest(_ left: ControlRequest, _ right: ControlRequest) -> Bool {
  left.action == right.action && left.id == right.id && left.label == right.label
    && left.duration == right.duration && left.until == right.until
    && left.displayAwake == right.displayAwake
    && left.lowPowerOverride == right.lowPowerOverride && left.closedLid == right.closedLid
    && left.removeLidPermission == right.removeLidPermission
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let data = fuzzData(bytes, count)
  // The server reads up to the first newline (its own limit is 64 KiB) and decodes that line.
  let line = Data(data.prefix(upTo: data.firstIndex(of: 10) ?? data.endIndex))
  guard let request = try? WireJSON.decode(ControlRequest.self, from: line) else { return 0 }

  do {
    let again = try WireJSON.decode(ControlRequest.self, from: try WireJSON.encode(request))
    require(sameRequest(request, again), "ControlRequest changed across encode and decode")
  } catch {
    invariantFailed("decoded ControlRequest failed to survive encode and decode: \(error)")
  }

  var engine = WakeEngine(now: now)
  let response = ControlRouter.handle(request, engine: &engine, now: now)
  require(response.ok || response.code != nil, "a failed response carries no code")
  _ = try? WireJSON.encode(response)
  return 0
}
