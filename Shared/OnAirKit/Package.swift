// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OnAirKit",
    platforms: [.macOS(.v26), .watchOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "OnAirKit", targets: ["OnAirKit"]),
    ],
    targets: [
        .target(name: "OnAirKit"),
        .testTarget(name: "OnAirKitTests", dependencies: ["OnAirKit"]),
    ]
)
