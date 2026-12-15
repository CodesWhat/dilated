import DilatedCore
import Foundation
import FuzzSupport

// Entry point: HistoryStore.load(now:), which reads history.jsonl (one SessionRecord per
// line) and history-active.json (an array of SessionRecord). The same bytes are tried as
// each file, then a loaded history is saved and loaded again.
private let now = Date(timeIntervalSinceReferenceDate: 818_700_000)

private func loadChecked(_ directory: URL) -> SessionHistory? {
  guard let history = try? HistoryStore(directory: directory).load(now: now) else { return nil }
  require(history.active.isEmpty, "a loaded history still has running records")
  require(history.records.count <= 2000, "a loaded history exceeds its record cap")
  require(
    Set(history.records.map(\.id)).count == history.records.count, "loaded record IDs repeat")
  for record in history.records {
    require(
      record.endedAt != nil && record.endReason != nil, "a loaded record has no end")
    require(record.duration >= 0, "a loaded record has a bad duration")
  }
  _ = history.statistics(now: now)
  return history
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let data = fuzzData(bytes, count)

  for name in ["history.jsonl", "history-active.json"] {
    let directory = Scratch.fresh(named: "history")
    Scratch.write(data, named: name, in: directory)
    guard let history = loadChecked(directory) else { continue }

    let saved = Scratch.fresh(named: "history-saved")
    let store = HistoryStore(directory: saved)
    do {
      try store.save(history, now: now)
    } catch {
      invariantFailed("a loaded history failed to save: \(error)")
    }
    guard let reloaded = loadChecked(saved) else {
      invariantFailed("a saved history failed to load again")
    }
    let original = Set(history.records.map(\.id))
    require(
      reloaded.records.allSatisfy { original.contains($0.id) },
      "a saved history gained records"
    )
  }
  return 0
}
