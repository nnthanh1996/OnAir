// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacHost",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "WatchClawHost", targets: ["WatchClawHost"]),
        .executable(name: "watchclaw", targets: ["watchclaw"]),
    ],
    dependencies: [
        .package(path: "../Shared/WatchClawKit"),
    ],
    targets: [
        // Everything testable: PromptHub, the local socket protocol, server and client.
        .target(name: "HostCore", dependencies: ["WatchClawKit"]),
        // Menu-bar app (debug UI for now; transports and agents arrive in later steps).
        .executableTarget(name: "WatchClawHost", dependencies: ["HostCore", "WatchClawKit"]),
        // `watchclaw ask …` — lives here to share the socket protocol types with the host.
        .executableTarget(name: "watchclaw", dependencies: ["HostCore", "WatchClawKit"]),
        .testTarget(name: "HostCoreTests", dependencies: ["HostCore", "WatchClawKit"]),
    ]
)
