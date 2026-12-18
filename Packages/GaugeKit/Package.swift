// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "GaugeKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GaugeCore", targets: ["GaugeCore"]),
        .library(name: "GaugeMLX", targets: ["GaugeMLX"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", .upToNextMinor(from: "3.33.0")),
        // Same range as mlx-swift-lm 3.33.x. Used directly for MLX's memory settings.
        .package(url: "https://github.com/ml-explore/mlx-swift", .upToNextMinor(from: "0.33.0")),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.4.0"),
    ],
    targets: [
        // Pure logic: must not depend on MLX, SwiftUI or UIKit.
        .target(name: "GaugeCore"),
        // The only target that may depend on MLX.
        .target(
            name: "GaugeMLX",
            dependencies: [
                "GaugeCore",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXVLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ]
        ),
        // Test support only. It deliberately has no product, so the app cannot link it.
        .target(name: "GaugeFixtures", dependencies: ["GaugeCore"]),
        .testTarget(name: "GaugeCoreTests", dependencies: ["GaugeCore", "GaugeFixtures"]),
        .testTarget(name: "GaugeFixturesTests", dependencies: ["GaugeFixtures"]),
        .testTarget(
            name: "GaugeMLXTests",
            dependencies: [
                "GaugeMLX", "GaugeFixtures", .product(name: "MLX", package: "mlx-swift"),
            ]
        ),
    ]
)
