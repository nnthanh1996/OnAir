// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WatchClawKit",
    platforms: [.macOS(.v26), .watchOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "WatchClawKit", targets: ["WatchClawKit"]),
    ],
    targets: [
        .target(name: "WatchClawKit"),
        .testTarget(name: "WatchClawKitTests", dependencies: ["WatchClawKit"]),
    ]
)
