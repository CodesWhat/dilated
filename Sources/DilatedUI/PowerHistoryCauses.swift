import Foundation
import IOKit

struct PowerHistoryCauses {
  var sleep: String?
  var wake: String?

  static func current() -> Self {
    let service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard service != 0 else { return Self() }
    defer { IOObjectRelease(service) }
    func read(_ key: String) -> String? {
      guard
        let value = IORegistryEntryCreateCFProperty(
          service, key as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? String
      else { return nil }
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
    return Self(sleep: read("Last Sleep Reason"), wake: read("Wake Reason") ?? read("Wake Type"))
  }
}
