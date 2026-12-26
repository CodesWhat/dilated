// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Dilated",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "DilatedCore", targets: ["DilatedCore"]),
    .library(name: "DilatedUI", targets: ["DilatedUI"]),
    .library(name: "DilatedControl", targets: ["DilatedControl"]),
    .executable(name: "DilatedApp", targets: ["Dilated"]),
    .executable(name: "dilated", targets: ["DilatedCLI"]),
  ],
  dependencies: [
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
    .package(url: "https://github.com/nalexn/ViewInspector", exact: "0.10.5"),
  ],
  targets: [
    .target(name: "DilatedCore"),
    .target(name: "DilatedControl", dependencies: ["DilatedCore"]),
    .target(
      name: "DilatedUpdates", dependencies: [.product(name: "Sparkle", package: "Sparkle")]),
    .target(
      name: "DilatedUI",
      dependencies: [
        "DilatedCore", "DilatedControl", "DilatedUpdates",
      ],
      resources: [.copy("Resources/MenuBar"), .copy("Resources/Fonts"), .copy("Resources/Sounds")],
      linkerSettings: [
        .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
      ]),
    .executableTarget(name: "Dilated", dependencies: ["DilatedUI"]),
    .executableTarget(name: "DilatedCLI", dependencies: ["DilatedCore", "DilatedControl"]),
    .testTarget(name: "DilatedCoreTests", dependencies: ["DilatedCore"]),
    .testTarget(name: "DilatedControlTests", dependencies: ["DilatedControl"]),
    .testTarget(
      name: "DilatedUITests",
      dependencies: [
        "DilatedUI", "DilatedUpdates", "DilatedCLI",
        .product(name: "ViewInspector", package: "ViewInspector"),
      ]),
  ]
)
