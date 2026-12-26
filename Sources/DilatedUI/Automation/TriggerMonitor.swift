import AppKit
import Darwin
import DilatedCore
import SystemConfiguration

struct NativeProcess: Identifiable, Sendable, Hashable {
  let id: Int32
  let name: String
  let path: String
  let identity: ProcessIdentity
}

#if !MAS_CHANNEL
  enum ProcessCatalog {
    static func pickerList(_ processes: [NativeProcess] = read()) -> [NativeProcess] {
      processes.sorted {
        let order = $0.name.localizedStandardCompare($1.name)
        return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
      }
    }

    private static func pids() -> [Int32] {
      let count = proc_listallpids(nil, 0)
      guard count > 0 else { return [] }
      var pids = [Int32](repeating: 0, count: Int(count) + 128)
      let found = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
      guard found > 0 else { return [] }
      return pids.prefix(min(Int(found), pids.count)).filter { $0 > 0 }
    }

    /// Names and paths of the processes `read` leaves out because macOS won't describe them, which
    /// is what happens for other users' processes. The executable path can still be read.
    static func unreadableNames() -> Set<String> {
      var names: Set<String> = []
      for pid in pids() {
        var info = proc_bsdinfo()
        guard
          proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info)))
            <= 0
        else { continue }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
        let executable = String(cString: path)
        names.insert(executable)
        names.insert(URL(fileURLWithPath: executable).lastPathComponent)
      }
      return names
    }

    static func read() -> [NativeProcess] {
      return pids().compactMap { pid in
        var info = proc_bsdinfo()
        guard
          proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info)))
            > 0,
          info.pbi_status != SZOMB
        else { return nil }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        let executable = length > 0 ? String(cString: path) : ""
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return nil }
        return NativeProcess(
          id: pid,
          name: executable.isEmpty
            ? String(cString: name) : URL(fileURLWithPath: executable).lastPathComponent,
          path: executable,
          identity: ProcessIdentity(
            pid: pid,
            startedAtMicroseconds: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
        )
      }
    }
  }
#endif

/// Which inputs the enabled rules need, computed in one pass over their criteria.
struct TriggerRequirements: Equatable {
  var processes = false
  var applications = false
  var cpu = false
  var networkThroughput = false
  var diskThroughput = false
  var idle = false
  var volumes = false
  var audioOutput = false
  var usb = false
  var wifi = false
  var bluetooth = false
  var media: MediaWatch = []
  var remoteSessions = false
  var calendar: CalendarWindow?

  init() {}

  /// `processes` stays false here: it depends on the process names the monitor extracts.
  init(criteria: [TriggerCriterion]) {
    for criterion in criteria.map(\.base) {
      switch criterion {
      case .application: applications = true
      case .cpu: cpu = true
      case .networkThroughput: networkThroughput = true
      case .diskThroughput: diskThroughput = true
      case .idle: idle = true
      case .volume: volumes = true
      case .audioOutput: audioOutput = true
      case .usb: usb = true
      case .wifi: wifi = true
      case .bluetooth: bluetooth = true
      case .mediaInUse: media.insert(.capture)
      case .audioPlaying: media.insert(.playback)
      case .remoteSession: remoteSessions = true
      case .calendarEvent(let lead, let trail, _) where criterion.isValid:
        calendar = CalendarWindow(
          leadMinutes: max(lead, calendar?.leadMinutes ?? 0),
          trailMinutes: max(trail, calendar?.trailMinutes ?? 0))
      default: break
      }
    }
  }
}

/// Delivers the store's callbacks on the main queue.
func dispatchNetworkCallbackOnMain(_ store: SCDynamicStore) {
  SCDynamicStoreSetDispatchQueue(store, .main)
}

/// Watches `NSWorkspace.runningApplications` and calls the handler on the main actor for each
/// change. Returns a closure that stops watching. The launch and quit notifications skip
/// background and LSUIElement apps, and this list includes them.
typealias RunningApplicationsObserver = (@escaping @MainActor () -> Void) -> () -> Void

func observeWorkspaceRunningApplications(
  _ handler: @escaping @MainActor () -> Void
) -> () -> Void {
  let observation = NSWorkspace.shared.observe(\.runningApplications, options: []) { _, _ in
    Task { @MainActor in handler() }
  }
  return { observation.invalidate() }
}

/// Runs `work` on the main actor after `delay` seconds.
typealias ChangeScheduler = (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void

func scheduleOnMainRunLoop(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
  let timer = Timer(timeInterval: delay, repeats: false) { _ in
    MainActor.assumeIsolated { work() }
  }
  RunLoop.main.add(timer, forMode: .common)
}

@MainActor final class TriggerMonitor {
  /// How long system notifications are gathered before one evaluation.
  static let coalescingDelay: TimeInterval = 0.1
  private let changed: () -> Void
  private let scheduleChange: ChangeScheduler
  private var changePending = false
  private let observeRunningApplications: RunningApplicationsObserver
  private var stopObservingRunningApplications: (() -> Void)?
  private let readPower: () -> PowerState
  private let audioOutput: AudioOutputObserver
  private let usb: USBDeviceObserver
  private let readUSB: () -> USBDeviceScan?
  private let wifi: WiFiObserver
  private let bluetooth: BluetoothObserver
  let calendarEvents: CalendarEventObserver
  private let media: any MediaActivitySource
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
  private let installPollTimer: (Timer) -> Void
  private var pollTimer: Timer?
  private var boundaryTimer: Timer?
  private var exits: [Int32: any DispatchSourceProcess] = [:]
  private var network: SCDynamicStore?
  private var requirements = TriggerRequirements()
  private var cpuSampler = CPUUsageSampler()
  private var lastCPUReading: (at: TimeInterval, value: Double?)?
  private var networkSampler = ThroughputSampler()
  private var lastNetworkReading: (at: TimeInterval, value: Double?)?
  private let readNetworkCounters: () -> [String: ThroughputCounters]?
  private var diskSampler = ThroughputSampler()
  private var lastDiskReading: (at: TimeInterval, value: Double?)?
  private let readDiskCounters: () -> [String: ThroughputCounters]?
  private let readUptime: () -> TimeInterval
  private let readCPUTicks: () -> [UInt32]?
  private var lastRemoteReading: (at: TimeInterval, value: RemoteSessionUsage?)?
  private let readRemoteSessions: () -> RemoteSessionUsage?
  var pollingInterval: TimeInterval? { pollTimer?.timeInterval }
  private var processNames: Set<String> = []
  private var processInstances: Set<ProcessIdentity> = []
  #if !MAS_CHANNEL
    private var readUnreadableNames: @Sendable () -> Set<String> = {
      ProcessCatalog.unreadableNames()
    }
    private var unreadableNames: Set<String> = []
    /// Scans numbered at or below `staleScans` began before the last wake or newly watched process.
    private var appliedScan = 0
    private var staleScans = 0
    private var scanIsCurrent: Bool {
      appliedScan > staleScans && processSnapshot?.isEmpty == false
    }
    /// No scan that began since the last wake or newly watched process has come back.
    private var awaitsScan: Bool { appliedScan <= staleScans }
    private var readProcesses: @Sendable () -> [NativeProcess] = { ProcessCatalog.read() }
    private var processSnapshot: [NativeProcess]?
    private var scanInFlight = false
    private var scanPending = false
    private(set) var applyingScan = false
    private var scanGeneration = 0
    /// pid -> `scansStarted` when it exited. A scan numbered at or below that began before the exit
    /// and may still list the pid.
    private var exitedPIDs: [Int32: Int] = [:]
    private(set) var scansStarted = 0
    /// Scans whose result was accepted and applied, whether or not the list changed. Tests wait on it.
    private(set) var scansApplied = 0
    /// Exit watcher events handled. The periodic poll also calls `changed`, so tests wait on this.
    private(set) var exitEventsHandled = 0
  #endif

  init(
    readPower: @escaping () -> PowerState, wifiAccess: WiFiAccess? = nil,
    readWiFi: (() -> Set<Data>?)? = nil, bluetoothAccess: BluetoothAccess? = nil,
    readUSB: @escaping () -> USBDeviceScan? = USBDeviceCatalog.scan,
    makeBluetoothSession: (() -> any BluetoothSession)? = nil,
    calendarAccess: CalendarAccess? = nil,
    makeCalendarReader: @escaping () -> any CalendarEventReading = { NativeCalendarEvents() },
    calendarClock: @escaping () -> Date = { Date() },
    calendarNotifications: NotificationCenter = .default,
    mediaSource: (any MediaActivitySource)? = nil,
    readNetworkCounters: @escaping () -> [String: ThroughputCounters]? = NetworkThroughputSource
      .read,
    readDiskCounters: @escaping () -> [String: ThroughputCounters]? = DiskThroughputSource.read,
    readUptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    readCPUTicks: @escaping () -> [UInt32]? = { NativeActivityInputs.cpuTicks() },
    readRemoteSessions: @escaping () -> RemoteSessionUsage? = RemoteSessionReader.read,
    workspaceNotifications: NotificationCenter? = nil,
    observeRunningApplications: @escaping RunningApplicationsObserver =
      observeWorkspaceRunningApplications,
    installPollTimer: @escaping (Timer) -> Void = { RunLoop.main.add($0, forMode: .common) },
    installNetworkCallback: (SCDynamicStore) -> Void = dispatchNetworkCallbackOnMain,
    scheduleChange: @escaping ChangeScheduler = scheduleOnMainRunLoop,
    changed: @escaping () -> Void
  ) {
    self.changed = changed
    self.scheduleChange = scheduleChange
    self.installPollTimer = installPollTimer
    self.observeRunningApplications = observeRunningApplications
    self.readPower = readPower
    self.readNetworkCounters = readNetworkCounters
    self.readDiskCounters = readDiskCounters
    self.readUptime = readUptime
    self.readCPUTicks = readCPUTicks
    self.readRemoteSessions = readRemoteSessions
    audioOutput = AudioOutputObserver(changed: changed)
    usb = USBDeviceObserver(changed: changed)
    self.readUSB = readUSB
    wifi = WiFiObserver(access: wifiAccess, readSSIDs: readWiFi, changed: changed)
    bluetooth = BluetoothObserver(
      access: bluetoothAccess, makeSession: makeBluetoothSession, changed: changed)
    calendarEvents = CalendarEventObserver(
      access: calendarAccess, makeReader: makeCalendarReader, now: calendarClock,
      notifications: calendarNotifications, changed: changed)
    media = mediaSource ?? NativeMediaActivity()
    let workspace = workspaceNotifications ?? NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
      NSWorkspace.didActivateApplicationNotification, NSWorkspace.didWakeNotification,
      NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
      NSWorkspace.didRenameVolumeNotification,
    ] { observe(name, center: workspace) }
    for name in [
      NSApplication.didChangeScreenParametersNotification, .NSSystemClockDidChange,
      .NSSystemTimeZoneDidChange,
    ] { observe(name, center: .default) }
    var context = SCDynamicStoreContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
      copyDescription: nil)
    network = SCDynamicStoreCreate(
      nil, "Dilated triggers" as CFString,
      { _, _, info in
        guard let info else { return }
        MainActor.assumeIsolated {
          Unmanaged<TriggerMonitor>.fromOpaque(info).takeUnretainedValue().changeSoon()
        }
      }, &context)
    if let network {
      SCDynamicStoreSetNotificationKeys(network, nil, ["State:/Network/.*"] as CFArray)
      installNetworkCallback(network)
    }
  }

  func configure(rules: [TriggerRule]) {
    let rules = rules.filter { $0.enabled && ($0.pausedUntil.map { $0 <= Date() } ?? true) }
    let watched = (processNames, processInstances)
    // The Mac App Store build can't use the process catalog, so saved process rules stay in the data and never match.
    #if MAS_CHANNEL
      processNames = []
      processInstances = []
    #else
      processNames = Set(
        rules.flatMap(\.criteria).compactMap {
          if case .process(let name) = $0.base { return name }
          return nil
        })
      processInstances = Set(
        rules.flatMap(\.criteria).compactMap {
          if case .processInstance(let identity) = $0.base { return identity }
          return nil
        })
      if !processNames.isSubset(of: watched.0) || !processInstances.isSubset(of: watched.1) {
        staleScans = scansStarted
      }
    #endif
    var needs = TriggerRequirements(criteria: rules.flatMap(\.criteria))
    needs.processes = !processNames.isEmpty || !processInstances.isEmpty
    requirements = needs
    if needs.applications {
      if stopObservingRunningApplications == nil {
        stopObservingRunningApplications = observeRunningApplications { [weak self] in
          self?.changeSoon()
        }
      }
    } else {
      stopObservingRunningApplications?()
      stopObservingRunningApplications = nil
    }
    audioOutput.setEnabled(needs.audioOutput)
    usb.setEnabled(needs.usb)
    wifi.setEnabled(needs.wifi)
    bluetooth.setEnabled(needs.bluetooth)
    calendarEvents.setWindow(needs.calendar)
    if needs.media.isEmpty {
      media.stop()
    } else {
      media.start(watching: needs.media, changed: changed)
    }
    if !requirements.cpu {
      cpuSampler = CPUUsageSampler()
      lastCPUReading = nil
    }
    if !requirements.networkThroughput {
      networkSampler = ThroughputSampler()
      lastNetworkReading = nil
    }
    if !requirements.diskThroughput {
      diskSampler = ThroughputSampler()
      lastDiskReading = nil
    }
    if !requirements.remoteSessions { lastRemoteReading = nil }
    let needsPolling =
      requirements.processes || requirements.cpu || requirements.networkThroughput
      || requirements.diskThroughput || requirements.idle || requirements.remoteSessions
      || requirements.calendar != nil
      || (requirements.wifi && wifi.isAuthorized)
    // Media callbacks are best-effort. A slow re-read also picks up changes on unwatched devices.
    let interval: TimeInterval? = needsPolling ? 5 : (requirements.media.isEmpty ? nil : 30)
    if pollingInterval != interval {
      pollTimer?.invalidate()
      pollTimer = interval.map { interval in
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
          MainActor.assumeIsolated { self?.changed() }
        }
        timer.tolerance = interval / 5
        installPollTimer(timer)
        return timer
      }
    }
    if !requirements.processes {
      for source in exits.values { source.cancel() }
      exits = [:]
      resetProcessScanning()
    }
  }

  private func resetProcessScanning() {
    #if !MAS_CHANNEL
      scanGeneration += 1
      scanPending = false
      processSnapshot = nil
      unreadableNames = []
      appliedScan = 0
      exitedPIDs = [:]
    #endif
  }

  #if !MAS_CHANNEL
    /// Enumerates processes off the main actor. Requests made while a scan runs coalesce into one
    /// follow-up scan, and a changed result is applied here, in order, before `changed` fires.
    private static let scanQueue = DispatchQueue(
      label: "com.codeswhat.dilated.process-scan", qos: .utility, attributes: .concurrent)

    private func requestProcessScan() {
      guard !scanInFlight else {
        scanPending = true
        return
      }
      scanInFlight = true
      scanPending = false
      scansStarted += 1
      let generation = scanGeneration
      let serial = scansStarted
      let reader = readProcesses
      let unreadableReader = readUnreadableNames
      Task { [weak self] in
        let (processes, unreadable) = await withCheckedContinuation { continuation in
          Self.scanQueue.async { continuation.resume(returning: (reader(), unreadableReader())) }
        }
        self?.finishProcessScan(
          processes, unreadable: unreadable, generation: generation, serial: serial)
      }
    }

    private func finishProcessScan(
      _ scanned: [NativeProcess], unreadable: Set<String>, generation: Int, serial: Int
    ) {
      scanInFlight = false
      if scanPending && requirements.processes { requestProcessScan() }
      guard generation == scanGeneration, requirements.processes else { return }
      defer { scansApplied += 1 }
      // A scan that began before a pid's exit may still list it. Drop it from that result.
      let processes = scanned.filter { exitedPIDs[$0.id].map { serial > $0 } ?? true }
      exitedPIDs = exitedPIDs.filter { serial <= $0.value }
      let previous = processSnapshot
      let wasCurrent = scanIsCurrent
      let wasAwaited = awaitsScan
      let hidden = unreadableNames.intersection(processNames)
      processSnapshot = processes
      unreadableNames = unreadable
      appliedScan = serial
      if previous.map(Set.init) != Set(processes) || wasCurrent != scanIsCurrent
        || wasAwaited != awaitsScan || hidden != unreadable.intersection(processNames)
      {
        // The owner re-reads synchronously from `changed`. That read must not start another
        // scan, or a list that churns on every scan would rescan back to back.
        applyingScan = true
        defer { applyingScan = false }
        changed()
      }
    }
  #endif

  func read() -> TriggerInputs {
    var input = TriggerInputs()
    input.applications = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    input.frontmostApplication = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    input.power = readPower()
    var displays = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    if CGGetActiveDisplayList(UInt32(displays.count), &displays, &count) == .success {
      input.displayCount = Int(count)
      input.mirroredDisplays = displays.prefix(Int(count)).contains {
        CGDisplayIsInMirrorSet($0) != 0
      }
      input.externalDisplayCount =
        displays.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }.count
    }
    if let network,
      let values = SCDynamicStoreCopyMultiple(
        network, nil, ["State:/Network/Global/.*", "State:/Network/Service/.*/IPv[46]"] as CFArray)
        as? [String: Any]
    {
      for case let value as [String: Any] in values.values {
        input.addresses.formUnion(value["Addresses"] as? [String] ?? [])
        if let router = value["Router"] as? String { input.gateways.insert(router) }
        input.dnsServers.formUnion(value["ServerAddresses"] as? [String] ?? [])
      }
      input.networkAvailable = true
    }
    if requirements.volumes { input.mountedVolumes = NativeActivityInputs.mountedVolumes() }
    if requirements.wifi { input.wifiSSIDs = wifi.read() }
    if requirements.bluetooth { input.connectedBluetoothDevices = bluetooth.read() }
    if !requirements.media.isEmpty { input.mediaUsage = media.read() }
    if requirements.calendar != nil {
      input.calendarEvents = calendarEvents.read()
      input.calendarEventsCurrent = calendarEvents.isCurrent
      input.calendarEventsPending = calendarEvents.isPending
    }
    if requirements.audioOutput && audioOutput.isMonitoring {
      input.audioOutputUID = AudioOutputCatalog.defaultUID()
    }
    if requirements.usb && usb.isMonitoring, let scan = readUSB() {
      input.usbDevices = Set(scan.devices.map(\.identity))
      input.usbDeviceUnreadable = scan.hasUnreadable
    }
    if requirements.idle { input.idleSeconds = NativeActivityInputs.idleSeconds() }
    if requirements.cpu {
      let uptime = readUptime()
      if lastCPUReading == nil || uptime - lastCPUReading!.at >= 4 {
        lastCPUReading = (uptime, cpuSampler.sample(readCPUTicks()))
      }
      input.cpuPercent = lastCPUReading?.value
    }
    if requirements.networkThroughput {
      let uptime = readUptime()
      if lastNetworkReading == nil || uptime - lastNetworkReading!.at >= 4 {
        lastNetworkReading = (uptime, networkSampler.sample(readNetworkCounters(), at: uptime))
      }
      input.networkBytesPerSecond = lastNetworkReading?.value
    }
    if requirements.diskThroughput {
      let uptime = readUptime()
      if lastDiskReading == nil || uptime - lastDiskReading!.at >= 4 {
        lastDiskReading = (uptime, diskSampler.sample(readDiskCounters(), at: uptime))
      }
      input.diskBytesPerSecond = lastDiskReading?.value
    }
    if requirements.remoteSessions {
      let uptime = readUptime()
      if lastRemoteReading == nil || uptime - lastRemoteReading!.at >= 4 {
        lastRemoteReading = (uptime, readRemoteSessions())
      }
      input.remoteSessions = lastRemoteReading?.value
    }
    #if !MAS_CHANNEL
      if requirements.processes {
        if !applyingScan { requestProcessScan() }
        let processes = processSnapshot ?? []
        input.processInstances = Set(processes.map(\.identity))
        input.processNames = Set(processes.flatMap { [$0.name, $0.path] }.filter { !$0.isEmpty })
        input.unreadableProcessNames = unreadableNames
        input.processesAvailable = scanIsCurrent
        input.processesPending = awaitsScan && scanInFlight
        let pids = Set(
          processes.filter {
            processNames.contains($0.name) || processNames.contains($0.path)
              || processInstances.contains($0.identity)
          }.map(
            \.id))
        for pid in exits.keys.filter({ !pids.contains($0) }) {
          exits.removeValue(forKey: pid)?.cancel()
        }
        for pid in pids where exits[pid] == nil {
          let source = DispatchSource.makeProcessSource(
            identifier: pid, eventMask: .exit, queue: .main)
          source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
              guard let self else { return }
              self.exits.removeValue(forKey: pid)?.cancel()
              self.processSnapshot?.removeAll { $0.id == pid }
              self.exitedPIDs[pid] = self.scansStarted
              self.exitEventsHandled += 1
              self.changed()
            }
          }
          exits[pid] = source
          source.resume()
        }
      }
    #endif
    return input
  }

  func schedule(at date: Date?) {
    boundaryTimer?.invalidate()
    boundaryTimer = nil
    guard let date else { return }
    let timer = Timer(fire: max(date, Date().addingTimeInterval(0.05)), interval: 0, repeats: false)
    { [weak self] _ in
      MainActor.assumeIsolated { self?.changed() }
    }
    timer.tolerance = 0.1
    RunLoop.main.add(timer, forMode: .common)
    boundaryTimer = timer
  }

  /// Notifications that arrive together share one `changed` call.
  private func changeSoon() {
    guard !changePending else { return }
    changePending = true
    scheduleChange(Self.coalescingDelay) { [weak self] in self?.flushPendingChange() }
  }

  /// Runs a gathered change now. The flag clears first, so a notification that arrives during the
  /// evaluation gets its own.
  func flushPendingChange() {
    guard changePending else { return }
    changePending = false
    changed()
  }

  func stop() {
    changePending = false
    audioOutput.stop()
    usb.stop()
    wifi.stop()
    bluetooth.stop()
    calendarEvents.stop()
    media.stop()
    stopObservingRunningApplications?()
    stopObservingRunningApplications = nil
    pollTimer?.invalidate()
    boundaryTimer?.invalidate()
    pollTimer = nil
    boundaryTimer = nil
    for source in exits.values { source.cancel() }
    exits = [:]
    for (center, observer) in observers { center.removeObserver(observer) }
    observers = []
    if let network { SCDynamicStoreSetDispatchQueue(network, nil) }
    network = nil
    cpuSampler = CPUUsageSampler()
    lastCPUReading = nil
    networkSampler = ThroughputSampler()
    lastNetworkReading = nil
    diskSampler = ThroughputSampler()
    lastDiskReading = nil
    lastRemoteReading = nil
    requirements = TriggerRequirements()
    resetProcessScanning()
  }

  private func observe(_ name: Notification.Name, center: NotificationCenter) {
    observers.append(
      (
        center,
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            if name == NSWorkspace.didWakeNotification {
              self?.cpuSampler = CPUUsageSampler()
              self?.lastCPUReading = nil
              self?.networkSampler = ThroughputSampler()
              self?.lastNetworkReading = nil
              self?.diskSampler = ThroughputSampler()
              self?.lastDiskReading = nil
              self?.lastRemoteReading = nil
              #if !MAS_CHANNEL
                if let self { self.staleScans = self.scansStarted }
              #endif
            }
            if [
              NSWorkspace.didWakeNotification, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
            ]
            .contains(name) {
              self?.calendarEvents.expire()
            }
            self?.changeSoon()
          }
        }
      ))
  }
}

#if !MAS_CHANNEL
  extension TriggerMonitor {
    /// Test seam for the direct build: swaps the process enumeration. The Mac App Store build has no such reader.
    convenience init(
      readPower: @escaping () -> PowerState,
      readProcesses: @escaping @Sendable () -> [NativeProcess],
      readUnreadableNames: @escaping @Sendable () -> Set<String> = { [] },
      workspaceNotifications: NotificationCenter? = nil,
      installNetworkCallback: (SCDynamicStore) -> Void = dispatchNetworkCallbackOnMain,
      changed: @escaping () -> Void
    ) {
      self.init(
        readPower: readPower, workspaceNotifications: workspaceNotifications,
        installNetworkCallback: installNetworkCallback, changed: changed)
      self.readProcesses = readProcesses
      self.readUnreadableNames = readUnreadableNames
    }
  }
#endif
