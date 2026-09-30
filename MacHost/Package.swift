// swift-tools-version: 6.2
import Foundation
import PackageDescription

// The host is a bare executable, so its Info.plist (privacy usage strings for Bluetooth and
// local network) is embedded into the binary's __TEXT,__info_plist section.
let hostInfoPlist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Support/OnAirHost-Info.plist").path

let package = Package(
    name: "MacHost",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "OnAirHost", targets: ["OnAirHost"]),
        .executable(name: "onair", targets: ["onair"]),
    ],
    dependencies: [
        .package(path: "../Shared/OnAirKit"),
        // Self-signed X.509 certificate for the host's TLS identity (avoids hand-rolled ASN.1).
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.9.0"),
    ],
    targets: [
        // Everything testable: PromptHub, the local socket protocol, server and client.
        .target(name: "HostCore", dependencies: [
            "OnAirKit",
            .product(name: "X509", package: "swift-certificates"),
        ]),
        // Menu-bar app (debug UI for now; transports and agents arrive in later steps).
        .executableTarget(
            name: "OnAirHost",
            dependencies: ["HostCore", "OnAirKit"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__info_plist", "-Xlinker", hostInfoPlist])]
        ),
        // `onair ask …` — lives here to share the socket protocol types with the host.
        .executableTarget(name: "onair", dependencies: ["HostCore", "OnAirKit"]),
        .testTarget(name: "HostCoreTests", dependencies: ["HostCore", "OnAirKit"]),
    ]
)
