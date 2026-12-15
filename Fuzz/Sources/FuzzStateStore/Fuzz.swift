import DilatedCore
import Foundation
import FuzzSupport

// Entry point: StateStore.load(), which reads holds.json at launch, then WakeEngine's
// restore from the snapshot it returns.
private let now = Date(timeIntervalSinceReferenceDate: 818_700_000)

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let data = fuzzData(bytes, count)
  let directory = Scratch.fresh(named: "state")
  Scratch.write(data, named: "holds.json", in: directory)
  guard let snapshot = try? StateStore(directory: directory).load() else { return 0 }

  do {
    let again = try JSONDecoder().decode(
      EngineSnapshot.self, from: try JSONEncoder().encode(snapshot))
    require(
      again.holds == snapshot.holds && again.released == snapshot.released
        && again.automationPaused == snapshot.automationPaused,
      "EngineSnapshot changed across encode and decode"
    )
  } catch {
    invariantFailed("decoded EngineSnapshot failed to survive encode and decode: \(error)")
  }

  var engine = WakeEngine(snapshot: snapshot, now: now)
  engine.tick(now: now.addingTimeInterval(60))
  _ = engine.snapshot
  _ = engine.takeHistoryEvents()
  return 0
}
