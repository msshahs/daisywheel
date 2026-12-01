// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Daisywheel",
  platforms: [.macOS(.v26)],
  targets: [
    // libwebp 1.5.0's encoder (BSD-3-Clause, Sources/CWebP/COPYING): WebP output, which ImageIO can't write.
    .target(name: "CWebP", exclude: ["COPYING", "PATENTS"],
            cSettings: [.headerSearchPath(".")]),
    // Drag logic, file output, folder grants, engines. No SwiftUI; AppKit only in DocEngine (text system). Fully unit-tested.
    .target(name: "DaisywheelCore", dependencies: ["CWebP"]),
    // Thin menu-bar app: event glue, wheel panel, drop target.
    .executableTarget(name: "Daisywheel", dependencies: ["DaisywheelCore"]),
    .testTarget(name: "DaisywheelCoreTests", dependencies: ["DaisywheelCore"]),
  ]
)
