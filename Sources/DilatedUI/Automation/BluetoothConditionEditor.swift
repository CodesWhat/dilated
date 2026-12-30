import AppKit
import DilatedCore
import SwiftUI

@MainActor struct BluetoothConditionEditor: View {
  #if DEBUG
    var didAppear: ((Self) -> Void)?
  #endif
  let device: BluetoothDeviceIdentity?
  let name: String
  let choose: (NativeBluetoothDevice) -> Void
  @State var access = BluetoothAccess.shared
  var readDevices: @MainActor () -> [NativeBluetoothDevice]? = { BluetoothCatalog.read() }
  @State private var devices: [NativeBluetoothDevice] = []
  @State private var readFailed = false
  @State private var cancelAccess: (@MainActor () -> Void)?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker(
        "Paired device",
        selection: Binding(
          get: { device },
          set: { selected in
            if let selection = devices.first(where: { $0.id == selected }) { choose(selection) }
          })
      ) {
        if !devices.contains(where: { $0.id == device }) {
          Text(
            verbatim: device.map { String(localized: "\(name) · \($0.address) (unavailable)") }
              ?? String(localized: "Choose a paired device")
          )
          .tag(device)
        }
        ForEach(devices) { selection in
          Text(
            verbatim: selection.connected
              ? String(localized: "\(selection.label) (connected)")
              : String(localized: "\(selection.label) (not connected)")
          )
          .tag(Optional(selection.id))
        }
      }
      Text(verbatim: access.status.message).font(DesignFont.sans(SettingsFont.detail))
        .foregroundStyle(DesignPalette.ink2)
      switch access.status {
      case .notDetermined:
        Button("Allow Bluetooth access") { access.request() }
      case .denied, .restricted:
        Button("Open Bluetooth privacy settings") {
          openSettings("com.apple.preference.security?Privacy_Bluetooth")
        }
      case .poweredOff:
        Button("Open Bluetooth settings") { openSettings("com.apple.BluetoothSettings") }
      default: EmptyView()
      }
      Button("Refresh paired devices") {
        access.refresh()
        refreshDevices()
      }.disabled(access.status != .poweredOn)
      if readFailed {
        Text("Couldn't read paired devices. Check access and try again.").font(
          DesignFont.sans(SettingsFont.detail))
      } else if access.status == .poweredOn && devices.isEmpty {
        Text("No paired devices are available. Pair the device in macOS Bluetooth settings first.")
          .font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
      }
      Text(
        "Matches this paired device by its Bluetooth address while connected. Doesn't scan, pair, connect or disconnect devices."
      ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
    }
    .onAppear {
      cancelAccess = access.observe { refreshDevices() }
      refreshDevices()
    }
    .onDisappear {
      cancelAccess?()
      cancelAccess = nil
    }
    #if DEBUG
      .onAppear { didAppear?(self) }
    #endif
  }

  private func refreshDevices() {
    guard access.status == .poweredOn else {
      devices = []
      readFailed = false
      return
    }
    let current = readDevices()
    devices = current ?? []
    readFailed = current == nil
  }

  private func openSettings(_ path: String) {
    if let url = URL(string: "x-apple.systempreferences:\(path)") { NSWorkspace.shared.open(url) }
  }
}
