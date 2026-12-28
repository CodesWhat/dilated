import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

struct TriggerSentenceTests {
  private static let usb = USBDeviceIdentity(vendorID: 1, productID: 2)
  private static let serialUSB = USBDeviceIdentity(vendorID: 1, productID: 2, serialNumber: "A1")

  @Test(
    arguments: [
      (
        TriggerCriterion.application(bundleID: "a.b", frontmostOnly: true),
        "While Editor is in front"
      ),
      (
        .processInstance(.init(pid: 12345, startedAtMicroseconds: 1)),
        "While process 12345 is running"
      ),
      (.power(onBattery: false), "While a power adapter is connected"),
      (.battery(minimum: 20, maximum: 80), "While the battery is between 20% and 80%"),
      (
        .displays(minimum: 2, maximum: 32, externalOnly: true),
        "While 2 to 32 external displays are connected"
      ),
      (
        .displays(minimum: 1, maximum: 3, externalOnly: true),
        "While 1 to 3 external displays are connected"
      ),
      (
        .displays(minimum: 1, maximum: 32, externalOnly: false),
        "While 1 to 32 displays are connected"
      ),
      (.mirrored(true), "While displays are mirrored"),
      (.mirrored(false), "While displays aren't mirrored"),
      (.network(address: "192.0.2.0/24"), "While the IP address is in 192.0.2.0/24"),
      (.gateway(address: "192.0.2.1"), "While the gateway is in 192.0.2.1"),
      (.dns(address: "192.0.2.53"), "While a DNS server is in 192.0.2.53"),
      (.wifi(ssid: Data("Studio".utf8)), "While Wi-Fi is “Studio”"),
      (.volume(path: "/Volumes/Work"), "While a volume is mounted at /Volumes/Work"),
      (.audioOutput(uid: "u", name: "Speakers"), "While sound goes to Speakers"),
      (.usb(device: usb, name: "Dongle"), "While a USB device like Dongle is connected"),
      (.usb(device: serialUSB, name: "Dongle"), "While Dongle is connected by USB"),
      (.bluetooth(device: nil, name: "Headphones"), "While Headphones is connected by Bluetooth"),
      (.cpu(percent: 40, atLeast: false), "While CPU use is at most 40%"),
      (
        .networkThroughput(kilobytesPerSecond: 1500, atLeast: true),
        "While network traffic is at least 1500 KB/s"
      ),
      (
        .networkThroughput(kilobytesPerSecond: 1500, atLeast: false),
        "While network traffic is at most 1500 KB/s"
      ),
      (
        .diskThroughput(kilobytesPerSecond: 2000, atLeast: true),
        "While disk traffic is at least 2000 KB/s"
      ),
      (
        .diskThroughput(kilobytesPerSecond: 2000, atLeast: false),
        "While disk traffic is at most 2000 KB/s"
      ),
      (.idle(seconds: 60, atLeast: true), "While you've been idle for at least 1 minute"),
      (.idle(seconds: 60, atLeast: false), "While you've been idle for at most 1 minute"),
      (.idle(seconds: 300, atLeast: true), "While you've been idle for at least 5 minutes"),
      (.idle(seconds: 300, atLeast: false), "While you've been idle for at most 5 minutes"),
      (.mediaInUse(source: .either), "While the camera or microphone is in use"),
      (.mediaInUse(source: .camera), "While the camera is in use"),
      (.mediaInUse(source: .microphone), "While the microphone is in use"),
      (.remoteSession(kind: .either), "While someone is connected by SSH or Screen Sharing"),
      (.remoteSession(kind: .ssh), "While someone is connected by SSH"),
      (.remoteSession(kind: .screenSharing), "While someone is connected by Screen Sharing"),
      (
        .calendarEvent(leadMinutes: 0, trailMinutes: 0, includeAllDay: false),
        "While a calendar event is on"
      ),
      (
        .calendarEvent(leadMinutes: 5, trailMinutes: 0, includeAllDay: false),
        "While a calendar event is on or starts within 5 min"
      ),
      (
        .calendarEvent(leadMinutes: 0, trailMinutes: 10, includeAllDay: false),
        "While a calendar event is on or ended within 10 min"
      ),
      (
        .calendarEvent(leadMinutes: 5, trailMinutes: 10, includeAllDay: true),
        "While a calendar event is on, from 5 min before to 10 min after"
      ),
      (
        .schedule(.init(weekdays: [1, 2, 3, 4, 5, 6, 7], startMinute: 0, endMinute: 0)),
        "While it's every day"
      ),
      (
        .schedule(.init(weekdays: [4, 2], startMinute: 1320, endMinute: 360)),
        "While it's Monday and Wednesday, 22:00–06:00"
      ),
    ] as [(TriggerCriterion, String)])
  func eachConditionReadsAsASentence(criterion: TriggerCriterion, expected: String) {
    let rule = TriggerRule(name: "Rule", criteria: [criterion])
    #expect(rule.sentence { _ in "Editor" } == expected)
  }

  @Test func severalExcludedConditionsAreJoinedWithOr() {
    let rule = TriggerRule(
      name: "Rule", criteria: [.not(.mirrored(true)), .not(.audioPlaying)])
    #expect(rule.sentence() == "Unless displays are mirrored or audio is playing")
  }
}
