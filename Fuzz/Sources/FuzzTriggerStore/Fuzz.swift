import DilatedCore
import Foundation
import FuzzSupport

// Entry points: TriggerStore.load(), which reads triggers-v2.json and the older
// triggers.json and reconciles them, and the [TriggerRule] decode behind both. The
// first byte picks the files: 0 writes the rest as triggers-v2.json, 1 as triggers.json,
// 2 splits the rest at the first newline into triggers-v2.json and triggers.json so the
// reconciliation path runs. Other values wrap onto those.
@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let input = fuzzData(bytes, count)
  guard let mode = input.first else { return 0 }
  let body = Data(input.dropFirst())
  let split = body.firstIndex(of: 10)
  let v2 = Data(body.prefix(upTo: split ?? body.endIndex))
  let legacy = split.map { Data(body.suffix(from: body.index(after: $0))) } ?? Data()

  for candidate in [v2, legacy, body] {
    guard let rules = try? JSONDecoder().decode([TriggerRule].self, from: candidate) else {
      continue
    }
    checkRoundTrip(
      rules,
      encode: { try JSONEncoder().encode($0) },
      decode: { try JSONDecoder().decode([TriggerRule].self, from: $0) }
    )
  }

  let directory = Scratch.fresh(named: "triggers")
  switch mode % 3 {
  case 0: Scratch.write(body, named: "triggers-v2.json", in: directory)
  case 1: Scratch.write(body, named: "triggers.json", in: directory)
  default:
    Scratch.write(v2, named: "triggers-v2.json", in: directory)
    Scratch.write(legacy, named: "triggers.json", in: directory)
  }
  guard let rules = try? TriggerStore(directory: directory).load() else { return 0 }
  require(rules.count <= 100, "a loaded trigger set exceeds its rule cap")
  require(Set(rules.map(\.id)).count == rules.count, "loaded trigger rule IDs repeat")
  for rule in rules {
    require(rule.validationMessage == nil, "a loaded rule fails its own validation")
  }
  return 0
}
