// swift-tools-version: 6.2
import Foundation
import PackageDescription

// The host is a bare executable, so its Info.plist (privacy usage strings for Bluetooth and
// local network) is embedded into the binary's __TEXT,__info_plist section.
let hostInfoPlist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Support/WatchClawHost-Info.plist").path

let package = Package(
    name: "MacHost",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "WatchClawHost", targets: ["WatchClawHost"]),
        .executable(name: "watchclaw", targets: ["watchclaw"]),
    ],
    dependencies: [
        .package(path: "../Shared/WatchClawKit"),
        // Self-signed X.509 certificate for the host's TLS identity (avoids hand-rolled ASN.1).
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.9.0"),
    ],
    targets: [
        // Everything testable: PromptHub, the local socket protocol, server and client.
        .target(name: "HostCore", dependencies: [
            "WatchClawKit",
            .product(name: "X509", package: "swift-certificates"),
        ]),
        // Menu-bar app (debug UI for now; transports and agents arrive in later steps).
        .executableTarget(
            name: "WatchClawHost",
            dependencies: ["HostCore", "WatchClawKit"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__info_plist", "-Xlinker", hostInfoPlist])]
        ),
        // `watchclaw ask …` — lives here to share the socket protocol types with the host.
        .executableTarget(name: "watchclaw", dependencies: ["HostCore", "WatchClawKit"]),
        .testTarget(name: "HostCoreTests", dependencies: ["HostCore", "WatchClawKit"]),
    ]
)
