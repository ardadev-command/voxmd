// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "voxmd",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-log", from: "1.6.0"),
    ],
    targets: [
        // Pure Swift domain layer: models, protocols, pipeline. No C or platform APIs.
        .target(
            name: "VoxMDCore",
            dependencies: [.product(name: "Logging", package: "swift-log")]
        ),
        .testTarget(name: "VoxMDCoreTests", dependencies: ["VoxMDCore"]),

        // Markdown output files and the on-disk journal.
        .target(
            name: "VoxMDStore",
            dependencies: ["VoxMDCore", .product(name: "Logging", package: "swift-log")]
        ),
        .testTarget(name: "VoxMDStoreTests", dependencies: ["VoxMDStore", "VoxMDCore"]),
    ]
)
