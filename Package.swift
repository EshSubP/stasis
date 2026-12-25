// swift-tools-version: 6.0
import PackageDescription

// Nothing here comes from outside this folder, so every product builds offline.
let package = Package(
    name: "Stasis",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MacProbe"),
        .target(name: "ProcessKit", dependencies: ["MacProbe"]),
        .target(name: "ChromeKit", dependencies: ["ProcessKit"]),
        .target(name: "ScoutBridge", dependencies: ["ProcessKit", "ChromeKit"]),
        .executableTarget(name: "StasisMCP", dependencies: ["ScoutBridge"]),
        .executableTarget(name: "StasisTabMap"),
        .executableTarget(name: "Stasis", dependencies: ["ProcessKit", "ChromeKit"],
                          resources: [.process("Resources")]),
        .testTarget(name: "ProcessKitTests", dependencies: ["ProcessKit"]),
        .testTarget(name: "ChromeKitTests", dependencies: ["ChromeKit", "ProcessKit"]),
        .testTarget(name: "ScoutBridgeTests", dependencies: ["ScoutBridge", "ChromeKit", "ProcessKit"])
    ]
)
