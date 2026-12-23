// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sidelight",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sidelight", targets: ["SidelightApp"]),
        .executable(name: "sidelight-probe", targets: ["SidelightProbe"]),
        .library(name: "SidelightCore", targets: ["SidelightCore"]),
    ],
    targets: [
        // Pure logic and protocols. No AppKit, no OS permissions, no network access of its own accord.
        .target(name: "SidelightCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        // Deterministic stand-ins for every protocol in the core. Used by tests and by Demo mode.
        .target(name: "SidelightFakes", dependencies: ["SidelightCore"], swiftSettings: [.swiftLanguageMode(.v6)]),
        // Adapters over documented macOS frameworks. Callback-heavy C APIs, hence language mode 5.
        .target(name: "SidelightMac", dependencies: ["SidelightCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "SidelightApp",
            dependencies: ["SidelightCore", "SidelightMac", "SidelightFakes"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Command-line harness: runs the real engine and a real model against a simulated desktop.
        .executableTarget(
            name: "SidelightProbe",
            dependencies: ["SidelightCore", "SidelightFakes"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SidelightCoreTests",
            dependencies: ["SidelightCore", "SidelightFakes"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
