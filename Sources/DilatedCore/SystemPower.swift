import Foundation
import IOKit.ps

public enum SystemPower {
  public static func read() -> PowerState {
    var state = PowerState(
      lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
      thermal: NativeClosedLidPower.thermal(ProcessInfo.processInfo.thermalState))
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
      state.sourceUnavailable = true
      return state
    }
    if let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? {
      state.onBattery = providing == kIOPSBatteryPowerValue
    } else {
      state.sourceUnavailable = true
    }
    let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
    for source in sources {
      guard
        let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
          as? [String: Any],
        description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
        let current = description[kIOPSCurrentCapacityKey] as? Int,
        let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
      else { continue }
      state.batteryPercent = min(100, max(0, current * 100 / maximum))
      break
    }
    return state
  }
}
