import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

/// Enums that gained a localized `title` keep their stored names, and the English doesn't move.
@MainActor struct LocalizedTitleTests {
  private func english(_ resource: LocalizedStringResource) -> String {
    String(localized: resource)
  }

  @Test func titlesMatchTheNamesTheyReplaced() {
    #expect(
      (SettingsPage.mainPages + SettingsPage.panes).map { english($0.title) } == [
        "Awake", "Triggers", "Agents", "Closed lid", "History", "General", "Keep awake",
        "Battery and safety", "Menu bar", "Shortcuts", "Notifications", "Drives", "Advanced",
        "About",
      ])
    #expect(TriggerKind.allCases.map { english($0.title) } == TriggerKind.allCases.map(\.rawValue))
    #expect(FeedbackCue.allCases.map { english($0.title) } == FeedbackCue.allCases.map(\.rawValue))
    #expect(
      AwakeInspectorModel.Owner.allCases.map { english($0.title) }
        == AwakeInspectorModel.Owner.allCases.map(\.rawValue))
    #expect(Motion.allCases.map { english($0.title) } == ["Subtle", "Lively", "Off"])
  }

  @Test func rawValuesAreByteIdentical() {
    #expect(
      SettingsPage.allCases.map(\.rawValue) == [
        "Overview", "Why Awake", "History", "General", "Menu Bar", "Keep Awake", "Battery & Safety",
        "Closed Lid", "Keyboard Shortcuts", "Notifications & Sounds", "Triggers",
        "Agents",
        "Keep Drives Awake", "Automation", "Advanced", "About",
      ])
    #expect(
      TriggerKind.allCases.map(\.rawValue) == [
        "Application", "Process", "Schedule", "Power source", "Specific process",
        "Display mirroring", "Battery level", "Displays", "IP address or subnet", "Gateway",
        "DNS server", "Wi-Fi network", "Mounted volume", "Audio output", "USB device",
        "Paired Bluetooth device", "CPU load", "Network throughput", "Disk throughput",
        "Idle time", "Camera or microphone in use", "Audio is playing", "Remote session",
        "Calendar event",
      ])
    #expect(FeedbackCue.allCases.map(\.rawValue) == ["Start", "End", "Extend"])
    #expect(
      AwakeInspectorModel.Owner.allCases.map(\.rawValue)
        == ["Dilated", "Other apps", "System", "Other processes"])
  }

  @Test func expiryActionsKeepTheirStoredNames() {
    let actions: [ExpiryAction] = [.quarterHour, .hour, .end]
    #expect(actions.map(\.rawValue) == ["+15m", "+1h", "End"])
    #expect(actions.map(\.title) == actions.map(\.rawValue))
  }

  @Test(arguments: [(Motion.subtle, "subtle"), (.lively, "lively"), (.off, "off")])
  func storedMotionIsByteIdentical(motion: Motion, stored: String) throws {
    var settings = AppSettings()
    settings.motion = motion
    #expect(try JSONEncoder().encode([motion]) == Data("[\"\(stored)\"]".utf8))
    let exported = try SettingsProfile(settings: settings).encoded()
    #expect(String(decoding: exported, as: UTF8.self).contains("\"motion\" : \"\(stored)\""))
  }

  @Test(arguments: [
    (TriggerCriterion.not(.mirrored(true)), "Not: Displays are mirrored"),
    (.mirrored(false), "Displays are not mirrored"),
    (.application(bundleID: "a.b", frontmostOnly: true), "a.b is frontmost"),
    (.application(bundleID: "a.b", frontmostOnly: false), "a.b is running"),
    (.process(name: "make"), "make is running"),
    (
      .processInstance(.init(pid: 12345, startedAtMicroseconds: 0)), "Process 12345 is running"
    ),
    (.power(onBattery: true), "On battery"),
    (.power(onBattery: false), "Power adapter connected"),
    (.battery(minimum: 20, maximum: 100), "Battery 20–100%"),
    (.displays(minimum: 1, maximum: 2, externalOnly: true), "1–2 external displays"),
    (.displays(minimum: 1, maximum: 2, externalOnly: false), "1–2 displays"),
    (.network(address: "10.0.0.1"), "IP address in 10.0.0.1"),
    (.gateway(address: "10.0.0.1"), "Gateway in 10.0.0.1"),
    (.dns(address: "10.0.0.1"), "DNS server in 10.0.0.1"),
    (.volume(path: "/Volumes/A"), "Volume mounted at /Volumes/A"),
    (.audioOutput(uid: "u", name: "Speakers"), "Sound output is Speakers"),
    (
      .usb(device: .init(vendorID: 1, productID: 2), name: "Key"),
      "USB connected: Key (any matching model)"
    ),
    (
      .usb(device: .init(vendorID: 1, productID: 2, serialNumber: "s"), name: "Key"),
      "USB connected: Key"
    ),
    (.bluetooth(device: nil, name: "Buds"), "Paired Bluetooth connected: Buds"),
    (.cpu(percent: 20, atLeast: true), "CPU use at least 20%"),
    (.cpu(percent: 20, atLeast: false), "CPU use at most 20%"),
    (.networkThroughput(kilobytesPerSecond: 12000, atLeast: true), "Network at least 12000 KB/s"),
    (.networkThroughput(kilobytesPerSecond: 12000, atLeast: false), "Network at most 12000 KB/s"),
    (.diskThroughput(kilobytesPerSecond: 12000, atLeast: true), "Disk at least 12000 KB/s"),
    (.diskThroughput(kilobytesPerSecond: 12000, atLeast: false), "Disk at most 12000 KB/s"),
    (.idle(seconds: 300, atLeast: true), "Idle at least 5 minutes"),
    (.idle(seconds: 300, atLeast: false), "Idle at most 5 minutes"),
    (.mediaInUse(source: .either), "Camera or microphone in use"),
    (.mediaInUse(source: .camera), "Camera in use"),
    (.mediaInUse(source: .microphone), "Microphone in use"),
    (.audioPlaying, "Audio is playing"),
    (.not(.audioPlaying), "Not: Audio is playing"),
  ])
  func triggerSummariesKeepTheirEnglish(criterion: TriggerCriterion, summary: String) {
    #expect(criterion.summary == summary)
  }

  @Test(arguments: [
    (0, "0 minutes before", "0 minutes after"),
    (1, "1 minute before", "1 minute after"),
    (5, "5 minutes before", "5 minutes after"),
  ])
  func calendarStepperTitlesAgreeWithTheCount(minutes: Int, before: String, after: String) {
    #expect(CalendarConditionEditor.leadTitle(minutes) == before)
    #expect(CalendarConditionEditor.trailTitle(minutes) == after)
  }

  @Test(arguments: [
    (1, "1 minute"), (30, "30 minutes"), (60, "1 hour"), (90, "90 minutes"),
  ])
  func batteryLimitTitlesAgreeWithTheCount(minutes: Int, title: String) {
    #expect(ClosedLidSettings.batteryLimitTitle(minutes) == title)
  }

  @Test(arguments: [(1, "1 minute"), (90, "90 minutes"), (10080, "10,080 minutes")])
  func defaultDurationTitlesAgreeWithTheCount(minutes: Int, title: String) {
    #expect(SettingsContent.defaultDurationTitle(minutes) == title)
  }

  @Test(arguments: [(1, "1 minute"), (90, "90 minutes")])
  func importPreviewDefaultDurationAgreesWithTheCount(minutes: Int, title: String) throws {
    var source = AppSettings()
    source.defaultMinutes = minutes
    let changes = try SettingsProfile(settings: source).changes(from: AppSettings())
    #expect(changes.first { $0.label == "Keep awake for" }?.after == title)
  }

  @Test(arguments: [
    (60.0, "Idle at least 1 minute", "Idle at most 1 minute"),
    (90.0, "Idle at least 1.5 minutes", "Idle at most 1.5 minutes"),
    (600.0, "Idle at least 10 minutes", "Idle at most 10 minutes"),
  ])
  func idleSummariesAgreeWithTheCount(seconds: Double, atLeast: String, atMost: String) {
    #expect(TriggerCriterion.idle(seconds: seconds, atLeast: true).summary == atLeast)
    #expect(TriggerCriterion.idle(seconds: seconds, atLeast: false).summary == atMost)
  }

  @Test func scheduleSummaryNamesDaysAndTimes() {
    let days = Calendar.current.shortWeekdaySymbols
    let summary = TriggerCriterion.schedule(
      .init(weekdays: [2, 3], startMinute: 540, endMinute: 1020)
    ).summary
    #expect(summary == "Schedule: \(days[1]), \(days[2]) · 09:00–17:00")
  }

  @Test func importPreviewDoesNotGroupLargeNumbers() throws {
    var source = AppSettings()
    source.defaultMinutes = 10080
    source.presets = [1440, 10080]
    source.dockMode = "always"
    source.motion = .off
    source.swapClicks = true
    let changes = try SettingsProfile(settings: source).changes(from: AppSettings())
    func after(_ label: String) -> String? { changes.first { $0.label == label }?.after }
    #expect(after("Keep awake for") == "10080 minutes")
    #expect(after("Duration presets") == "1440 min, 10080 min")
    #expect(after("Show in Dock") == "Always")
    #expect(after("Animation") == "Off")
    #expect(after("Click the menu bar icon to") == "Start or stop")
  }
}
