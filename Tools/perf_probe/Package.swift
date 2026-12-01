// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "perf_probe",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../../Backend/StrandAnalytics"),
        .package(path: "../../Backend/WhoopStore"),
        .package(path: "../../Backend/WhoopProtocol"),
    ],
    targets: [
        .executableTarget(name: "perf_probe", dependencies: [
            .product(name: "StrandAnalytics", package: "StrandAnalytics"),
            .product(name: "WhoopStore", package: "WhoopStore"),
            .product(name: "WhoopProtocol", package: "WhoopProtocol"),
        ]),
    ]
)
