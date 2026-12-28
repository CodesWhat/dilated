import AppKit
import DilatedCore
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

#if DEBUG
  @MainActor struct TriggerConditionEditorTests {
    /// The rule editor mounted with one condition, driven through its controls and Save.
    @MainActor private final class Editor {
      private final class Box {
        var editor: TriggerRuleEditor?
        var criterion: (any View)?
        var saved: [TriggerRule] = []
        var failure: (any Error)?
      }
      private let box = Box()
      private var host: NSHostingView<TriggerRuleEditor>?

      init(_ criterion: TriggerCriterion) throws {
        _ = NSApplication.shared
        FontRegistry.registerBundledFonts()
        let box = box
        var editor = TriggerRuleEditor(
          rule: TriggerRule(name: "Rule", criteria: [criterion]),
          save: {
            if let failure = box.failure { throw failure }
            box.saved.append($0)
          }, remove: {})
        editor.didAppear = { box.editor = $0 }
        editor.criterionDidAppear = { box.criterion = $0 }
        host = NSHostingView(rootView: editor)
        try render()
      }

      var saved: [TriggerRule] { box.saved }
      var failure: (any Error)? {
        get { box.failure }
        set { box.failure = newValue }
      }

      func render() throws {
        let view = try #require(host)
        view.setFrameSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
      }

      func condition() throws -> InspectableView<ViewType.ClassifiedView> {
        try #require(box.criterion).inspect()
      }
      func editor() throws -> InspectableView<ViewType.ClassifiedView> {
        try #require(box.editor).inspect()
      }
      func field(_ label: String) throws -> InspectableView<ViewType.TextField> {
        try condition().find(ViewType.TextField.self) {
          try $0.labelView().text().string() == label
        }
      }
      func stepper(_ label: String) throws -> InspectableView<ViewType.Stepper> {
        try condition().find(ViewType.Stepper.self) {
          try $0.labelView().text().string() == label
        }
      }
      func picker(_ label: String) throws -> InspectableView<ViewType.Picker> {
        try condition().find(ViewType.Picker.self) {
          try $0.labelView().text().string() == label
        }
      }
      func toggle(_ label: String) throws -> InspectableView<ViewType.Toggle> {
        try condition().find(ViewType.Toggle.self) {
          try $0.labelView().text().string() == label
        }
      }
      func save() throws -> [TriggerCriterion]? {
        try editor().find(button: "Save").tap()
        return box.saved.last?.criteria
      }
      func close() {
        host = nil
        box.editor = nil
        box.criterion = nil
      }
    }

    @Test func processNameIsSaved() throws {
      let editor = try Editor(.process(name: "make"))
      defer { editor.close() }
      try editor.field("Executable name or full path").setInput("/usr/bin/ninja")
      try editor.render()
      #expect(try editor.save() == [.process(name: "/usr/bin/ninja")])
    }

    @Test func raisingTheBatteryMinimumLiftsTheMaximum() throws {
      let editor = try Editor(.battery(minimum: 50, maximum: 50))
      defer { editor.close() }
      try editor.stepper("At least 50%").increment()
      try editor.render()
      #expect(try editor.save() == [.battery(minimum: 51, maximum: 51)])
    }

    @Test func loweringTheBatteryMaximumLowersTheMinimum() throws {
      let editor = try Editor(.battery(minimum: 50, maximum: 50))
      defer { editor.close() }
      try editor.stepper("At most 50%").decrement()
      try editor.render()
      #expect(try editor.save() == [.battery(minimum: 49, maximum: 49)])
    }

    @Test func batteryLimitsMoveAloneWhileTheRangeStaysValid() throws {
      let editor = try Editor(.battery(minimum: 20, maximum: 80))
      defer { editor.close() }
      try editor.stepper("At least 20%").increment()
      try editor.render()
      try editor.stepper("At most 80%").decrement()
      try editor.render()
      #expect(try editor.save() == [.battery(minimum: 21, maximum: 79)])
    }

    @Test(arguments: [true, false])
    func raisingTheDisplayMinimumLiftsTheMaximum(external: Bool) throws {
      let editor = try Editor(.displays(minimum: 2, maximum: 2, externalOnly: external))
      defer { editor.close() }
      try editor.stepper("At least 2").increment()
      try editor.render()
      #expect(try editor.save() == [.displays(minimum: 3, maximum: 3, externalOnly: external)])
    }

    @Test(arguments: [true, false])
    func loweringTheDisplayMaximumLowersTheMinimum(external: Bool) throws {
      let editor = try Editor(.displays(minimum: 2, maximum: 2, externalOnly: external))
      defer { editor.close() }
      try editor.stepper("At most 2").decrement()
      try editor.render()
      #expect(try editor.save() == [.displays(minimum: 1, maximum: 1, externalOnly: external)])
    }

    @Test(arguments: [true, false])
    func ignoringTheBuiltInDisplayIsSaved(external: Bool) throws {
      let editor = try Editor(.displays(minimum: 2, maximum: 3, externalOnly: external))
      defer { editor.close() }
      try editor.toggle("Ignore built-in display").tap()
      try editor.render()
      #expect(try editor.save() == [.displays(minimum: 2, maximum: 3, externalOnly: !external)])
    }

    @Test(arguments: [MediaSource.camera, .microphone])
    func mediaSourceIsSaved(source: MediaSource) throws {
      let editor = try Editor(.mediaInUse(source: .either))
      defer { editor.close() }
      try editor.picker("Watch").select(value: source)
      try editor.render()
      #expect(try editor.save() == [.mediaInUse(source: source)])
    }

    @Test func scheduleWeekdaysAreAddedAndRemoved() throws {
      let editor = try Editor(
        .schedule(.init(weekdays: [2, 3], startMinute: 540, endMinute: 1020)))
      defer { editor.close() }
      let names = Calendar.current.shortWeekdaySymbols
      try editor.toggle(names[0]).tap()
      try editor.render()
      #expect(
        try editor.save()
          == [.schedule(.init(weekdays: [1, 2, 3], startMinute: 540, endMinute: 1020))])
      try editor.toggle(names[2]).tap()
      try editor.render()
      #expect(
        try editor.save()
          == [.schedule(.init(weekdays: [1, 2], startMinute: 540, endMinute: 1020))])
    }

    @Test func anAbsentAudioOutputShowsUnavailableAndIsKept() throws {
      let criterion = TriggerCriterion.audioOutput(
        uid: "dilated-test-absent-output", name: "Studio Speakers")
      let editor = try Editor(criterion)
      defer { editor.close() }
      _ = try editor.picker("Sound output").find(text: "Studio Speakers (unavailable)")
      #expect(try editor.save() == [criterion])
    }

    @Test(arguments: [
      (
        String?.none,
        "Without a serial number, this matches any connected device of the same model."
      ),
      (
        String?.some("dilated-test-absent-serial"),
        "Matches this device by its serial number, including after reconnecting to another port."
      ),
    ])
    func anAbsentUSBDeviceShowsNotConnectedAndIsKept(serial: String?, note: String) throws {
      let criterion = TriggerCriterion.usb(
        device: .init(vendorID: 0xFFFF, productID: 0xFFFE, serialNumber: serial), name: "Dongle")
      let editor = try Editor(criterion)
      defer { editor.close() }
      _ = try editor.picker("USB device").find(text: "Dongle (not connected)")
      _ = try editor.condition().find(text: note)
      #expect(try editor.save() == [criterion])
    }

    @Test func aUSBConditionWithoutADeviceDoesNotDescribeAMatch() throws {
      let editor = try Editor(.usb(device: .init(vendorID: 0, productID: 0), name: ""))
      defer { editor.close() }
      _ = try editor.picker("USB device").find(text: "Choose a USB device")
      for start in ["Without a serial number", "Matches this device"] {
        #expect(
          (try? editor.condition().find(textWhere: { text, _ in text.hasPrefix(start) })) == nil)
      }
    }

    private struct SaveFailure: LocalizedError {
      var errorDescription: String? { "The disk is full." }
    }

    @Test func aFailedSaveShowsItsErrorAndKeepsTheEdit() throws {
      let editor = try Editor(.process(name: "make"))
      defer { editor.close() }
      try editor.field("Executable name or full path").setInput("ninja")
      try editor.render()
      editor.failure = SaveFailure()
      #expect((try? editor.editor().find(text: "The disk is full.")) == nil)
      #expect(try editor.save() == nil)
      try editor.render()
      _ = try editor.editor().find(text: "The disk is full.")
      #expect(try editor.field("Executable name or full path").input() == "ninja")
      editor.failure = nil
      #expect(try editor.save() == [.process(name: "ninja")])
    }

    @Test func cancellingSavesNothing() throws {
      let editor = try Editor(.process(name: "make"))
      defer { editor.close() }
      try editor.field("Executable name or full path").setInput("ninja")
      try editor.render()
      try editor.editor().find(button: "Cancel").tap()
      #expect(editor.saved.isEmpty)
    }
  }
#endif
