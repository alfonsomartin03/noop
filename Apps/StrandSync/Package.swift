// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "StrandSync",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "StrandSync", targets: ["StrandSync"])],
    dependencies: [
        .package(path: "../../Backend/WhoopProtocol"),
        .package(path: "../../Backend/WhoopStore"),
        .package(path: "../../Backend/StrandAnalytics"),
    ],
    targets: [
        .target(name: "StrandSync", dependencies: ["WhoopProtocol", "WhoopStore", "StrandAnalytics"]),
        .testTarget(name: "StrandSyncTests", dependencies: ["StrandSync"]),
    ]
)
