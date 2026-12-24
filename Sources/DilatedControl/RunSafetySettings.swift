import DilatedCore
import Foundation

/// The battery, heat and Low Power Mode settings `dilated run` reads from the app's settings.json when the
/// app isn't reachable, so the local engine refuses the same holds the app would.
public struct RunSafetySettings: Equatable, Sendable {
  public var batteryFloor: Int?
  /// Absent means true, matching how the app decodes its settings.
  public var batteryFloorIgnoresAC = true
  public var overrideLowPower = false
  public var heatStop = false

  public init(
    batteryFloor: Int? = nil, batteryFloorIgnoresAC: Bool = true, overrideLowPower: Bool = false,
    heatStop: Bool = false
  ) {
    self.batteryFloor = batteryFloor
    self.batteryFloorIgnoresAC = batteryFloorIgnoresAC
    self.overrideLowPower = overrideLowPower
    self.heatStop = heatStop
  }

  /// A missing file means the defaults. An unreadable or malformed one throws.
  public static func read(from file: URL) throws -> RunSafetySettings {
    var result = RunSafetySettings()
    guard FileManager.default.fileExists(atPath: file.path),
      let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        as? [String: Any]
    else { return result }
    if let floor = settings["batteryFloor"] as? Int, floor > 0 {
      result.batteryFloor = min(100, max(10, floor))
    }
    if let ignoresAC = settings["batteryFloorIgnoresAC"] as? Bool {
      result.batteryFloorIgnoresAC = ignoresAC
    }
    result.overrideLowPower = settings["overrideLowPower"] as? Bool == true
    result.heatStop = settings["heatStop"] as? Bool == true
    return result
  }

  public func engine(power: PowerState) -> WakeEngine {
    WakeEngine(
      power: power, batteryFloor: batteryFloor, batteryFloorIgnoresAC: batteryFloorIgnoresAC,
      heatStop: heatStop)
  }
}
