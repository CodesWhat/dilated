import DilatedCore
import Foundation
import FuzzSupport

// Entry points the closed-lid watchdog trusts from disk and argv. The first byte picks
// one: 0 writes the rest as closed-lid-session.json and runs ClosedLidMarkerStore.read(),
// 1 writes it as the heartbeat file and runs readHeartbeat(), 2 splits it at NUL bytes into
// the arguments of ClosedLidWatchdogCommand.parse(_:), and 3 builds a heartbeat from the
// bytes with writeHeartbeat(generation:count:at:) and checks its line format. Other values
// wrap onto those.
private func fuzzMarker(_ body: Data) {
  let directory = Scratch.fresh(named: "marker")
  Scratch.write(body, named: ClosedLidMarkerStore.fileName, in: directory)
  guard let first = ClosedLidMarkerStore(directory: directory).read() else { return }

  // The store writes dates as ISO 8601 seconds, so one round trip may drop a fraction;
  // the second must be stable.
  let copy = Scratch.fresh(named: "marker-copy")
  let store = ClosedLidMarkerStore(directory: copy)
  do {
    try store.write(first)
    guard let second = store.read() else {
      invariantFailed("a written closed-lid marker could not be read back")
    }
    try store.write(second)
    require(store.read() == second, "ClosedLidSessionMarker changed across a second write and read")
    require(
      second.pid == first.pid && second.processStartMicros == first.processStartMicros
        && second.generation == first.generation,
      "ClosedLidSessionMarker lost an identity field across write and read"
    )
  } catch {
    invariantFailed("a decoded closed-lid marker failed to write: \(error)")
  }
}

private func fuzzHeartbeat(_ body: Data) {
  let directory = Scratch.fresh(named: "heartbeat")
  Scratch.write(body, named: ClosedLidMarkerStore.heartbeatFileName, in: directory)
  let store = ClosedLidMarkerStore(directory: directory)
  guard let text = store.readHeartbeat() else {
    invariantFailed("a heartbeat file that was just written could not be read")
  }
  require(text == String(decoding: body, as: UTF8.self), "readHeartbeat altered the file text")
  store.clearHeartbeat()
  require(store.readHeartbeat() == nil, "clearHeartbeat left the heartbeat readable")
}

private func fuzzHeartbeatWrite(_ body: Data) {
  guard body.count >= 32 else { return }
  let bytes = [UInt8](body.prefix(32))
  let uuid = UUID(
    uuid: (
      bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
      bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
    ))
  let count = bytes[16..<24].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
  let raw = bytes[24..<32].reduce(Int64(0)) { $0 << 8 | Int64($1) }
  // The app only ever beats with Date(), so keep the clock within a few thousand years.
  let seconds = raw % 100_000_000_000
  let directory = Scratch.fresh(named: "heartbeat-write")
  let store = ClosedLidMarkerStore(directory: directory)
  store.writeHeartbeat(
    generation: uuid, count: count, at: Date(timeIntervalSince1970: TimeInterval(seconds)))
  guard let line = store.readHeartbeat() else {
    invariantFailed("writeHeartbeat produced no readable heartbeat")
  }
  require(
    line == "\(uuid.uuidString) \(count) \(seconds)\n",
    "heartbeat line is not '<generation> <count> <seconds>'"
  )
}

private func fuzzWatchdogArguments(_ body: Data) {
  let arguments = body.split(separator: 0, omittingEmptySubsequences: false).map {
    String(decoding: $0, as: UTF8.self)
  }
  guard let launch = ClosedLidWatchdogCommand.parse(arguments) else { return }
  require(launch.pid > 0, "the watchdog accepted a non-positive pid")
  require(launch.marker.path.hasPrefix("/"), "the watchdog accepted a relative marker path")
  guard let again = ClosedLidWatchdogCommand.parse(ClosedLidWatchdogCommand.arguments(for: launch))
  else {
    invariantFailed("watchdog arguments built from an accepted launch were rejected")
  }
  // Compare the path, not the URL: URL equality also tracks a trailing slash that .path drops.
  require(
    again.pid == launch.pid && again.generation == launch.generation
      && again.marker.path == launch.marker.path,
    "ClosedLidWatchdogLaunch changed across arguments and parse"
  )
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let input = fuzzData(bytes, count)
  guard let mode = input.first else { return 0 }
  let body = Data(input.dropFirst())
  switch mode % 4 {
  case 0: fuzzMarker(body)
  case 1: fuzzHeartbeat(body)
  case 2: fuzzWatchdogArguments(body)
  default: fuzzHeartbeatWrite(body)
  }
  return 0
}
