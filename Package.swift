// swift-tools-version: 6.0
import PackageDescription
import Foundation

// The monitor and stdio bridge can both be built offline without a terminal emulator.
let terminal = ProcessInfo.processInfo.environment["STASIS_TERMINAL"] == "1"
let appDependencies: [Target.Dependency] = ["ProcessKit", "ChromeKit"] + (terminal ? ["ScoutTerminal"] : [])
let appSettings: [SwiftSetting] = terminal ? [SwiftSetting.define("STASIS_TERMINAL")] : []
let package = Package(
    name: "Stasis",
    platforms: [.macOS(.v14)],
    dependencies: terminal ? [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git",
                 revision: "222bb3b8dfeeb64ebc37873f5564e5fd241fcbb5")
    ] : [],
    targets: [
        .target(name: "MacProbe"),
        .target(name: "ProcessKit", dependencies: ["MacProbe"]),
        .target(name: "ChromeKit", dependencies: ["ProcessKit"]),
        .target(name: "ScoutBridge", dependencies: ["ProcessKit", "ChromeKit"]),
        .executableTarget(name: "StasisMCP", dependencies: ["ScoutBridge"]),
        .executableTarget(name: "StasisTabMap"),
        .executableTarget(name: "Stasis", dependencies: appDependencies,
                          resources: [.process("Resources")],
                          swiftSettings: appSettings),
        .testTarget(name: "ProcessKitTests", dependencies: ["ProcessKit"]),
        .testTarget(name: "ChromeKitTests", dependencies: ["ChromeKit", "ProcessKit"]),
        .testTarget(name: "ScoutBridgeTests", dependencies: ["ScoutBridge", "ChromeKit", "ProcessKit"])
    ] + (terminal ? [
        .testTarget(name: "ScoutTerminalTests", dependencies: ["ScoutTerminal", "ProcessKit"]),
        .target(name: "ScoutTerminal", dependencies: ["ProcessKit", .product(name: "SwiftTerm", package: "SwiftTerm")])
    ] : [])
)
