import DilatedControl
import DilatedCore
import Foundation
import FuzzSupport

// Entry point: RunSafetySettings.read(from:), which `dilated run` uses on the app's
// settings.json when the app isn't reachable.
@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let data = fuzzData(bytes, count)
  let directory = Scratch.fresh(named: "run-safety")
  Scratch.write(data, named: "settings.json", in: directory)
  let file = directory.appendingPathComponent("settings.json")
  guard let settings = try? RunSafetySettings.read(from: file) else { return 0 }
  if let floor = settings.batteryFloor {
    require((10...100).contains(floor), "the battery floor \(floor) is outside 10 to 100")
  }
  // A settings file that is missing entirely means the defaults.
  let missing = directory.appendingPathComponent("absent.json")
  require(
    (try? RunSafetySettings.read(from: missing)) == RunSafetySettings(),
    "a missing settings file did not give the defaults"
  )
  return 0
}
