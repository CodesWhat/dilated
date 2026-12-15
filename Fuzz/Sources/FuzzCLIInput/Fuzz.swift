import DilatedControl
import DilatedCore
import Foundation
import FuzzSupport

// Entry point: CLIInput.parse(_:), the `dilated` command line parser. The input is the
// argument list, split on NUL bytes.
@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let data = fuzzData(bytes, count)
  let arguments = data.split(separator: 0, omittingEmptySubsequences: false).map {
    String(decoding: $0, as: UTF8.self)
  }
  guard let input = try? CLIInput.parse(arguments) else { return 0 }

  if let request = input.request {
    if let duration = request.duration {
      require(duration.isFinite && duration > 0, "parsed a non-positive or non-finite duration")
    }
    require(
      request.duration == nil || request.until == nil, "parsed both a duration and an until time")
    require(
      !request.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || request.label == "Command line",
      "parsed an empty label"
    )
    _ = LocalSocketClient.usesAdminPrompt(request)
  }
  return 0
}
