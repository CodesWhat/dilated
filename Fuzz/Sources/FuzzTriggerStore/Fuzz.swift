import DilatedCore
import Foundation
import FuzzSupport

// Entry points: TriggerStore.load(), which reads triggers-v2.json and the older
// triggers.json, and the [TriggerRule] decode behind both. The same bytes are tried as
// each file.
@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let data = fuzzData(bytes, count)

  if let rules = try? JSONDecoder().decode([TriggerRule].self, from: data) {
    checkRoundTrip(
      rules,
      encode: { try JSONEncoder().encode($0) },
      decode: { try JSONDecoder().decode([TriggerRule].self, from: $0) }
    )
  }

  for name in ["triggers-v2.json", "triggers.json"] {
    let directory = Scratch.fresh(named: "triggers")
    Scratch.write(data, named: name, in: directory)
    guard let rules = try? TriggerStore(directory: directory).load() else { continue }
    require(rules.count <= 100, "a loaded trigger set exceeds its rule cap")
    require(
      Set(rules.map(\.id)).count == rules.count, "loaded trigger rule IDs repeat")
    for rule in rules {
      require(rule.validationMessage == nil, "a loaded rule fails its own validation")
    }
  }
  return 0
}
