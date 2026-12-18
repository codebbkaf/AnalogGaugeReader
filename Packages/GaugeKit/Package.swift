// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "GaugeKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GaugeCore", targets: ["GaugeCore"]),
    ],
    targets: [
        // Pure logic: must not depend on MLX, SwiftUI or UIKit.
        .target(name: "GaugeCore"),
        // Test support only. It deliberately has no product, so the app cannot link it.
        .target(name: "GaugeFixtures", dependencies: ["GaugeCore"]),
        .testTarget(name: "GaugeCoreTests", dependencies: ["GaugeCore", "GaugeFixtures"]),
        .testTarget(name: "GaugeFixturesTests", dependencies: ["GaugeFixtures"]),
    ]
)
