import AppKit
import DilatedCore
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

#if DEBUG
  @MainActor private final class FakeLocation: WiFiAuthorizationSource {
    let permission: WiFiPermission
    var changed: (@MainActor () -> Void)?
    init(_ permission: WiFiPermission) { self.permission = permission }
    func request() {}
  }

  @MainActor private final class FakeBluetooth: BluetoothAuthorizationSource {
    let status: BluetoothStatus
    var changed: (@MainActor () -> Void)?
    init(_ status: BluetoothStatus) { self.status = status }
    func activate() {}
    func request() {}
    func stop() {}
  }

  @MainActor private func draw(_ view: NSView) throws {
    view.setFrameSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
  }

  @MainActor struct DeviceConditionEditorTests {
    /// The Wi-Fi editor with a stand-in for Location access and the network read.
    @MainActor private final class Network {
      private final class Box {
        var view: WiFiConditionEditor?
        var ssid: Data
        init(_ ssid: Data) { self.ssid = ssid }
      }
      private let box: Box
      private var host: NSHostingView<WiFiConditionEditor>?
      var ssid: Data { box.ssid }

      init(
        ssid: Data = Data(), permission: WiFiPermission = .allowed,
        networks: Set<Data>? = []
      ) throws {
        _ = NSApplication.shared
        FontRegistry.registerBundledFonts()
        let box = Box(ssid)
        self.box = box
        let source = FakeLocation(permission)
        var view = WiFiConditionEditor(
          ssid: Binding(get: { box.ssid }, set: { box.ssid = $0 }),
          access: WiFiAccess { source }, readSSIDs: { networks })
        view.didAppear = { box.view = $0 }
        host = NSHostingView(rootView: view)
        try render()
      }
      func render() throws { try draw(try #require(host)) }
      func live() throws -> InspectableView<ViewType.ClassifiedView> {
        try #require(box.view).inspect()
      }
      func has(_ text: String) throws -> Bool { (try? live().find(text: text)) != nil }
      func readNetwork() throws {
        try live().find(button: "Get current Wi-Fi network").tap()
        try render()
      }
      func close() {
        host = nil
        box.view = nil
      }
    }

    private let noNetwork =
      "No Wi-Fi network name is available. Check your connection and Location access."
    private let readError = "Couldn't read the current Wi-Fi network. Try again."

    @Test func typingANetworkNameStoresItsUTF8Bytes() throws {
      let editor = try Network()
      defer { editor.close() }
      try editor.live().find(ViewType.TextField.self).setInput(" Café ")
      #expect(editor.ssid == Data(" Café ".utf8))
    }

    @Test func aNameOverThirtyTwoBytesShowsItsCount() throws {
      // 17 two-byte characters: under 32 characters, over 32 bytes.
      let long = try Network(ssid: Data(String(repeating: "é", count: 17).utf8))
      defer { long.close() }
      #expect(try long.has("This name uses 34 bytes. Use at most 32."))
      let limit = try Network(ssid: Data(String(repeating: "a", count: 32).utf8))
      defer { limit.close() }
      #expect(
        (try? limit.live().find(textWhere: { text, _ in text.hasPrefix("This name uses") }))
          == nil)
    }

    @Test func aNameThatIsNotTextShowsItsLabelAndCanBeReplaced() throws {
      let editor = try Network(ssid: Data([0xff, 0x00]))
      defer { editor.close() }
      #expect(try editor.has("Selected network: SSID 0xff00"))
      #expect((try? editor.live().find(ViewType.TextField.self)) == nil)
      try editor.live().find(button: "Enter a network name").tap()
      #expect(editor.ssid == Data())
      _ = try editor.live().find(ViewType.TextField.self)
    }

    @Test(
      arguments: [
        (
          WiFiPermission.notDetermined, "Allow Location access to read Wi-Fi network names.",
          "Allow Location access"
        ),
        (.allowed, "Location access allowed.", nil),
        (
          .denied,
          "Location access denied. Allow Dilated in Privacy & Security → Location Services.",
          "Open Location settings"
        ),
        (.restricted, "Location access is restricted on this Mac.", "Open Location settings"),
        (
          .disabled,
          "Location Services is off. Enable it in Privacy & Security → Location Services.",
          "Open Location settings"
        ),
      ] as [(WiFiPermission, String, String?)])
    func eachLocationStateShowsItsMessageAndButton(
      permission: WiFiPermission, message: String, button: String?
    ) throws {
      let editor = try Network(permission: permission)
      defer { editor.close() }
      #expect(try editor.has(message))
      for title in ["Allow Location access", "Open Location settings"] {
        #expect(((try? editor.live().find(button: title)) != nil) == (title == button))
      }
      let read = try editor.live().find(button: "Get current Wi-Fi network")
      #expect(read.isDisabled() == (permission != .allowed))
    }

    @Test func useNetworkPicksTheCurrentName() throws {
      let editor = try Network(networks: [Data("Studio".utf8)])
      defer { editor.close() }
      #expect((try? editor.live().find(button: "Use Studio")) == nil)
      try editor.readNetwork()
      try editor.live().find(button: "Use Studio").tap()
      #expect(editor.ssid == Data("Studio".utf8))
      #expect(try !editor.has(noNetwork) && !editor.has(readError))
    }

    @Test func aFailedNetworkReadShowsTheError() throws {
      let editor = try Network(networks: nil)
      defer { editor.close() }
      #expect(try !editor.has(readError))
      try editor.readNetwork()
      #expect(try editor.has(readError) && !editor.has(noNetwork))
    }

    @Test func noCurrentNetworkSaysSo() throws {
      let editor = try Network(networks: [])
      defer { editor.close() }
      #expect(try !editor.has(noNetwork))
      try editor.readNetwork()
      #expect(try editor.has(noNetwork) && !editor.has(readError))
    }

    /// The Bluetooth editor with a stand-in for authorization and the paired-device read.
    @MainActor private final class Paired {
      private final class Box {
        var view: BluetoothConditionEditor?
        var chosen: [NativeBluetoothDevice] = []
      }
      private let box = Box()
      private var host: NSHostingView<BluetoothConditionEditor>?
      var chosen: [NativeBluetoothDevice] { box.chosen }

      init(
        device: BluetoothDeviceIdentity? = nil, status: BluetoothStatus = .poweredOn,
        devices: [NativeBluetoothDevice]? = []
      ) throws {
        _ = NSApplication.shared
        FontRegistry.registerBundledFonts()
        let box = box
        let source = FakeBluetooth(status)
        var view = BluetoothConditionEditor(
          device: device, name: "Studio", choose: { box.chosen.append($0) },
          access: BluetoothAccess { source }, readDevices: { devices })
        view.didAppear = { box.view = $0 }
        host = NSHostingView(rootView: view)
        try draw(try #require(host))
      }
      func live() throws -> InspectableView<ViewType.ClassifiedView> {
        try #require(box.view).inspect()
      }
      func has(_ text: String) throws -> Bool { (try? live().find(text: text)) != nil }
      func close() {
        host = nil
        box.view = nil
      }
    }

    private let noDevices =
      "No paired devices are available. Pair the device in macOS Bluetooth settings first."
    private let pairedError = "Couldn't read paired devices. Check access and try again."

    private func device(_ suffix: String, connected: Bool) throws -> NativeBluetoothDevice {
      try #require(
        NativeBluetoothDevice(
          address: "01:23:45:67:89:\(suffix)", name: "Speaker \(suffix)", paired: true,
          connected: connected))
    }

    @Test func aSavedDeviceThatIsNotListedShowsUnavailable() throws {
      let saved = try #require(BluetoothDeviceIdentity(address: "01:23:45:67:89:ff"))
      let editor = try Paired(device: saved, devices: [device("ab", connected: true)])
      defer { editor.close() }
      #expect(try editor.has("Studio · \(saved.address) (unavailable)"))
      #expect(editor.chosen.isEmpty)
    }

    @Test func choosingAListedDevicePassesItOn() throws {
      let first = try device("ab", connected: true)
      let second = try device("ac", connected: false)
      let editor = try Paired(devices: [first, second])
      defer { editor.close() }
      #expect(try editor.has("Choose a paired device"))
      #expect(try editor.has("\(first.label) (connected)"))
      #expect(try editor.has("\(second.label) (not connected)"))
      try editor.live().find(ViewType.Picker.self).select(value: Optional(second.id))
      #expect(editor.chosen == [second])
      #expect(try !editor.has(noDevices) && !editor.has(pairedError))
    }

    @Test func aFailedPairedDeviceReadShowsTheError() throws {
      let editor = try Paired(devices: nil)
      defer { editor.close() }
      #expect(try editor.has(pairedError) && !editor.has(noDevices))
    }

    @Test func noPairedDevicesSaysSo() throws {
      let editor = try Paired(devices: [])
      defer { editor.close() }
      #expect(try editor.has(noDevices) && !editor.has(pairedError))
    }

    @Test(
      arguments: [
        (
          BluetoothStatus.notDetermined, "Allow Bluetooth access to choose a paired device.",
          "Allow Bluetooth access"
        ),
        (
          .denied, "Bluetooth access denied. Allow Dilated in Privacy & Security → Bluetooth.",
          "Open Bluetooth privacy settings"
        ),
        (
          .restricted, "Bluetooth access is restricted on this Mac.",
          "Open Bluetooth privacy settings"
        ),
        (.unknown, "Checking Bluetooth availability…", nil),
        (.resetting, "Bluetooth is restarting. Device conditions are waiting.", nil),
        (.unsupported, "Bluetooth isn't available on this Mac.", nil),
        (
          .poweredOff, "Bluetooth is off. Turn it on to use device conditions.",
          "Open Bluetooth settings"
        ),
        (.poweredOn, "Bluetooth access allowed.", nil),
      ] as [(BluetoothStatus, String, String?)])
    func eachBluetoothStateShowsItsMessageAndButton(
      status: BluetoothStatus, message: String, button: String?
    ) throws {
      // A failed read, so the error would show if the editor read while not powered on.
      let editor = try Paired(status: status, devices: nil)
      defer { editor.close() }
      #expect(try editor.has(message))
      for title in [
        "Allow Bluetooth access", "Open Bluetooth privacy settings", "Open Bluetooth settings",
      ] {
        #expect(((try? editor.live().find(button: title)) != nil) == (title == button))
      }
      let refresh = try editor.live().find(button: "Refresh paired devices")
      #expect(refresh.isDisabled() == (status != .poweredOn))
      #expect(try editor.has(pairedError) == (status == .poweredOn))
    }
  }
#endif
