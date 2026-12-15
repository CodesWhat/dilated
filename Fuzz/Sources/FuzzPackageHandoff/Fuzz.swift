import DilatedControl
import DilatedCore
import Foundation
import FuzzSupport

// Entry points: PackageHandoffStore.peek() and requirePrepared(app:now:), which read
// package-handoff.json before an upgrade or uninstall. The first byte picks which one runs
// over the rest of the input (even: peek, odd: requirePrepared). Both run against an app
// at /Applications/Dilated.app and a fixed clock.
private let now = Date(timeIntervalSinceReferenceDate: 818_700_000)
private let app = URL(fileURLWithPath: "/Applications/Dilated.app")

private func same(_ left: PackageHandoff, _ right: PackageHandoff) -> Bool {
  left.intent == right.intent && left.appPath == right.appPath
    && left.preparedAt == right.preparedAt && left.helperWasApproved == right.helperWasApproved
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let input = fuzzData(bytes, count)
  guard let mode = input.first else { return 0 }
  let body = Data(input.dropFirst())
  let directory = Scratch.fresh(named: "handoff")
  Scratch.write(body, named: "package-handoff.json", in: directory)
  let store = PackageHandoffStore(directory: directory)

  if mode % 2 == 0 {
    guard let first = store.peek() else { return 0 }
    require(body.count <= 16384, "peek accepted a handoff over its size cap")
    let copy = PackageHandoffStore(directory: Scratch.fresh(named: "handoff-copy"))
    do {
      try copy.save(first)
    } catch {
      invariantFailed("a decoded PackageHandoff failed to save: \(error)")
    }
    guard let second = copy.peek() else {
      invariantFailed("a saved PackageHandoff could not be read back")
    }
    require(same(first, second), "PackageHandoff changed across save and peek")
    return 0
  }

  guard let handoff = try? store.requirePrepared(app: app, now: now) else { return 0 }
  require(body.count <= 16384, "requirePrepared accepted a handoff over its size cap")
  require(handoff.appPath == app.resolvingSymlinksInPath().path, "handoff is for another app")
  require(
    (0...600).contains(now.timeIntervalSince(handoff.preparedAt)),
    "requirePrepared accepted a handoff outside its ten minute window"
  )
  require(store.peek() != nil, "requirePrepared accepted a file peek rejects")
  return 0
}
