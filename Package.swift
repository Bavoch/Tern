// swift-tools-version: 5.9
import PackageDescription

let package = Package(name: "Tern", platforms: [.macOS(.v13)], targets: [
    .executableTarget(name: "TernGuard", path: "Guard"),
    .target(name: "PortCheck", path: "PortCheck"),
    .target(name: "BridgeKit", dependencies:["PortCheck"], path: "BridgeKit"),
    .executableTarget(name: "TernBridge", dependencies: ["BridgeKit"], path: "Bridge"),
    .executableTarget(name: "Tern", dependencies: ["BridgeKit", "PortCheck", "TernGuard"], path: "macOS"),
    .testTarget(name: "TernTests", dependencies: ["Tern", "BridgeKit"], path: "Tests")
])
