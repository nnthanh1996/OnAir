// swift-tools-version: 6.2
import PackageDescription

// The Mac app itself is the `OnAirMac` target in Apps/project.yml (Xcode writes the App Intents
// metadata Siri reads; SwiftPM doesn't). This package holds everything testable, and `onair`.
let package = Package(
    name: "MacHost",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "HostCore", targets: ["HostCore"]),
        .library(name: "OnAirFlow", targets: ["OnAirFlow"]),
        .executable(name: "onair", targets: ["onair"]),
    ],
    dependencies: [
        .package(path: "../Shared/OnAirKit"),
        // Self-signed X.509 certificate for the host's TLS identity (avoids hand-rolled ASN.1).
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.9.0"),
    ],
    targets: [
        // Flow model, node registry, validator and the pure engine. Foundation only, no UI.
        .target(name: "OnAirFlow"),
        // Everything testable: PromptHub, the local socket protocol, server and client.
        .target(name: "HostCore", dependencies: [
            "OnAirKit", "OnAirFlow",
            .product(name: "X509", package: "swift-certificates"),
        ]),
        // `onair ask …` — lives here to share the socket protocol types with the host.
        .executableTarget(name: "onair", dependencies: ["HostCore", "OnAirKit"]),
        .testTarget(name: "HostCoreTests", dependencies: ["HostCore", "OnAirKit", "OnAirFlow"]),
        .testTarget(name: "OnAirFlowTests", dependencies: ["OnAirFlow"]),
    ]
)
