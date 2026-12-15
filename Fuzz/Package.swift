// swift-tools-version: 6.2
//
// libFuzzer harnesses for the DilatedCore and DilatedControl decoders. This package is
// not part of the app build. Build it with the swift.org open-source toolchain through
// ../scripts/run-fuzz.sh; Xcode's Swift cannot link -sanitize=fuzzer on macOS.
//
// Sources/DilatedCore and Sources/DilatedControl are symlinks to the app's real
// sources, so the harnesses exercise the exact files the app ships. The harnesses
// import them as ordinary modules, so they can only reach public API.

import PackageDescription

let decoderTargets = [
  "ControlRequest",
  "CLIInput",
  "URLInput",
  "DurationPhrase",
  "SessionHistory",
  "StateStore",
  "TriggerStore",
  "ClosedLidMarker",
  "AgentHooks",
  "PackageHandoff",
  "RunSafetySettings",
]

let package = Package(
  name: "DilatedFuzz",
  platforms: [.macOS(.v26)],
  products: decoderTargets.map { .executable(name: "Fuzz\($0)", targets: ["Fuzz\($0)"]) },
  targets: [
    .target(name: "DilatedCore"),
    .target(name: "DilatedControl", dependencies: ["DilatedCore"]),
    .target(name: "FuzzSupport"),
  ]
    + decoderTargets.map {
      .executableTarget(
        name: "Fuzz\($0)",
        dependencies: ["DilatedCore", "DilatedControl", "FuzzSupport"]
      )
    }
)
