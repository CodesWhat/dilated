import DilatedControl
import DilatedCore
import Foundation
import FuzzSupport

// Entry point: URLInput.parse(_:), the dilated:// automation link parser.
@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let text = String(decoding: fuzzData(bytes, count), as: UTF8.self)
  guard let url = URL(string: text), let request = try? URLInput.parse(url) else { return 0 }

  require(
    [.start, .stopAll, .toggle].contains(request.action),
    "a link produced an action it can't name: \(request.action)"
  )
  if let duration = request.duration {
    require(duration.isFinite && duration > 0, "parsed a non-positive or non-finite duration")
  }
  require(
    request.duration == nil || request.until == nil, "parsed both a duration and an until time")
  if request.action == .stopAll {
    require(request.duration == nil && request.until == nil, "a stop link carried a timer")
  }
  return 0
}
