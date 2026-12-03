// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "strain_replay",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../../Backend/StrandAnalytics"),
        .package(path: "../../Backend/WhoopStore"),
        .package(path: "../../Backend/WhoopProtocol"),
    ],
    targets: [
        .executableTarget(name: "strain_replay", dependencies: [
            .product(name: "StrandAnalytics", package: "StrandAnalytics"),
            .product(name: "WhoopStore", package: "WhoopStore"),
            .product(name: "WhoopProtocol", package: "WhoopProtocol"),
        ]),
        .executableTarget(name: "workout_end", dependencies: [
            .product(name: "StrandAnalytics", package: "StrandAnalytics"),
            .product(name: "WhoopStore", package: "WhoopStore"),
            .product(name: "WhoopProtocol", package: "WhoopProtocol"),
        ]),
    ]
)
