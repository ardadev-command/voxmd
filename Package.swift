// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "voxmd",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "voxmd", targets: ["voxmd"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-log", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
        .package(url: "https://github.com/LebJe/TOMLKit", from: "0.6.0"),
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

        // TOML configuration: typed model, defaults, validation and platform paths.
        .target(
            name: "VoxMDConfig",
            dependencies: [.product(name: "TOMLKit", package: "TOMLKit")]
        ),
        .testTarget(name: "VoxMDConfigTests", dependencies: ["VoxMDConfig"]),

        // Command-line entry point.
        .executableTarget(
            name: "voxmd",
            dependencies: [
                "VoxMDConfig",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
    ]
)
