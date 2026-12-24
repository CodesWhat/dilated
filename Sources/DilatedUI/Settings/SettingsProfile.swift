import DilatedControl
import Foundation

struct SettingsProfile: Codable, Equatable, Sendable {
  var schemaVersion = 1
  var defaultMinutes: Int
  var presets: [Int]
  var allowDisplaySleep: Bool
  /// Absent in files exported before this setting existed; importing one leaves the local value alone.
  var screenSaverAfterIdle: Bool?
  var screenSaverIdleMinutes: Int?
  var glyph: Glyph
  var motion: Motion
  var countdown: Bool
  var countdownFormat: CountdownFormat
  var countdownSeconds: CountdownSeconds
  var countdownHourCycle: CountdownHourCycle
  var countdownTextSize: CountdownTextSize
  var swapClicks: Bool
  var lowOpacityIdle: Bool
  var dockMode: String

  init(settings: AppSettings) {
    defaultMinutes = settings.defaultMinutes
    presets = settings.presets
    allowDisplaySleep = settings.allowDisplaySleep
    screenSaverAfterIdle = settings.screenSaverAfterIdle
    screenSaverIdleMinutes = settings.screenSaverIdleMinutes
    glyph = settings.glyph
    motion = settings.motion
    countdown = settings.countdown
    countdownFormat = settings.countdownFormat
    countdownSeconds = settings.countdownSeconds
    countdownHourCycle = settings.countdownHourCycle
    countdownTextSize = settings.countdownTextSize
    swapClicks = settings.swapClicks
    lowOpacityIdle = settings.lowOpacityIdle
    dockMode = settings.dockMode
  }

  private func validate() throws {
    guard schemaVersion == 1 else {
      throw InputError(String(localized: "This preferences file uses an unsupported version."))
    }
    guard (0...10080).contains(defaultMinutes), (1...10).contains(presets.count),
      Set(presets).count == presets.count, presets.allSatisfy({ (1...10080).contains($0) }),
      DockIconMode(rawValue: dockMode) != nil,
      screenSaverIdleMinutes.map(ScreenSaverIdle.choices.contains) ?? true
    else {
      throw InputError(
        String(localized: "The preferences file contains invalid durations or appearance settings.")
      )
    }
  }

  func encoded() throws -> Data {
    try validate()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(self)
  }
  static func decode(_ data: Data) throws -> Self {
    guard data.count <= 65536 else {
      throw InputError(String(localized: "Choose a preferences file smaller than 64 KB."))
    }
    let profile = try JSONDecoder().decode(Self.self, from: data)
    try profile.validate()
    return profile
  }
  static func read(from url: URL) throws -> Self {
    guard url.isFileURL else {
      throw InputError(String(localized: "Choose a local preferences file."))
    }
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard values.isRegularFile == true, let size = values.fileSize, size <= 65536 else {
      throw InputError(
        String(localized: "Choose a regular preferences file smaller than 64 KB."))
    }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    return try decode(file.read(upToCount: 65537) ?? Data())
  }
  func write(to url: URL) throws {
    try encoded().write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }
  func applying(to current: AppSettings) throws -> AppSettings {
    try validate()
    var candidate = current
    candidate.defaultMinutes = defaultMinutes
    candidate.presets = presets.sorted()
    candidate.allowDisplaySleep = allowDisplaySleep
    candidate.screenSaverAfterIdle = screenSaverAfterIdle ?? current.screenSaverAfterIdle
    candidate.screenSaverIdleMinutes = screenSaverIdleMinutes ?? current.screenSaverIdleMinutes
    candidate.glyph = glyph
    candidate.useCustomGlyph = false
    candidate.motion = motion
    candidate.countdown = countdown
    candidate.countdownFormat = countdownFormat
    candidate.countdownSeconds = countdownSeconds
    candidate.countdownHourCycle = countdownHourCycle
    candidate.countdownTextSize = countdownTextSize
    candidate.swapClicks = swapClicks
    candidate.lowOpacityIdle = lowOpacityIdle
    candidate.dockMode = dockMode
    return candidate
  }

  struct Change: Identifiable {
    var id: String { label }
    let label: String
    let before: String
    let after: String
  }
  func changes(from current: AppSettings) -> [Change] {
    let old = SettingsProfile(settings: current)
    let previous = old.descriptions(
      icon: current.useCustomGlyph ? String(localized: "Custom PNG") : current.glyph.label)
    var incoming = self
    incoming.screenSaverAfterIdle = screenSaverAfterIdle ?? current.screenSaverAfterIdle
    incoming.screenSaverIdleMinutes = screenSaverIdleMinutes ?? current.screenSaverIdleMinutes
    return zip(previous, incoming.descriptions(icon: glyph.label)).compactMap { before, after in
      guard before.1 != after.1 else { return nil }
      return Change(label: after.0, before: before.1, after: after.1)
    }
  }
  /// The idle time shows while the saver is off too, so a profile that only changes it still previews as a change.
  private var screenSaverDescription: String {
    let minutes = String(screenSaverIdleMinutes ?? ScreenSaverIdle.defaultMinutes)
    let idle = String(localized: "\(minutes) min idle")
    return screenSaverAfterIdle == true
      ? String(localized: "After \(idle)") : String(localized: "Off (\(idle))")
  }
  private func descriptions(icon: String) -> [(String, String)] {
    let on = String(localized: "On")
    let off = String(localized: "Off")
    let minutes = String(defaultMinutes)
    let dock =
      dockMode == "always"
      ? String(localized: "Always")
      : dockMode == "never"
        ? String(localized: "Never") : String(localized: "While a window is open")
    return [
      (
        String(localized: "Default duration"),
        defaultMinutes == 0
          ? String(localized: "Indefinite") : String(localized: "\(minutes) minutes")
      ),
      (
        String(localized: "Duration presets"),
        presets.sorted().map { String(localized: "\(String($0)) min") }.joined(separator: ", ")
      ),
      (String(localized: "Allow display sleep"), allowDisplaySleep ? on : off),
      (String(localized: "Start screen saver while awake"), screenSaverDescription),
      (String(localized: "Menu bar icon"), icon),
      (String(localized: "Icon motion"), String(localized: motion.title)),
      (String(localized: "Show countdown"), countdown ? on : off),
      (String(localized: "Countdown format"), countdownFormat.label),
      (String(localized: "Countdown seconds"), countdownSeconds.label),
      (String(localized: "Clock format"), countdownHourCycle.label),
      (String(localized: "Countdown text size"), countdownTextSize.label),
      (
        String(localized: "Menu opens with"),
        swapClicks ? String(localized: "Right click") : String(localized: "Left click")
      ),
      (String(localized: "Dim idle icon"), lowOpacityIdle ? on : off),
      (String(localized: "Show in Dock"), dock),
    ]
  }
}
