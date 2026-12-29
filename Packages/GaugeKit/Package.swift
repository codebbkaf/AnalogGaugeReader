// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "GaugeKit",
    // iOS 18 / macOS 15: the minimum of the MCP Swift SDK (the app itself targets iOS 26.6).
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "GaugeCore", targets: ["GaugeCore"]),
        .library(name: "GaugeMLX", targets: ["GaugeMLX"]),
        .library(name: "GaugeMCP", targets: ["GaugeMCP"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", .upToNextMinor(from: "3.33.0")),
        // Same range as mlx-swift-lm 3.33.x. Used directly for MLX's memory settings.
        .package(url: "https://github.com/ml-explore/mlx-swift", .upToNextMinor(from: "0.33.0")),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.4.0"),
        // The official MCP Swift SDK, pinned: its API changed a lot before 1.0.
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk", exact: "1.0.0"),
    ],
    targets: [
        // Pure logic: must not depend on MLX, SwiftUI or UIKit.
        .target(name: "GaugeCore"),
        // The only target that may depend on MLX.
        .target(
            name: "GaugeMLX",
            dependencies: [
                "GaugeCore",
                // For `ToolCallingModel` (GaugeMCP itself has no MLX, so there is no cycle).
                "GaugeMCP",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXVLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ]
        ),
        // The app's MCP server (in-process only). Must not depend on MLX.
        .target(
            name: "GaugeMCP",
            dependencies: ["GaugeCore", .product(name: "MCP", package: "swift-sdk")]
        ),
        // Test support only. It deliberately has no product, so the app cannot link it.
        .target(name: "GaugeFixtures", dependencies: ["GaugeCore"]),
        .testTarget(name: "GaugeCoreTests", dependencies: ["GaugeCore", "GaugeFixtures"]),
        .testTarget(name: "GaugeFixturesTests", dependencies: ["GaugeFixtures"]),
        .testTarget(
            name: "GaugeMCPTests",
            dependencies: ["GaugeMCP", .product(name: "MCP", package: "swift-sdk")]
        ),
        .testTarget(
            name: "GaugeMLXTests",
            dependencies: [
                "GaugeMLX", "GaugeFixtures", "GaugeMCP", .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
    ]
)
