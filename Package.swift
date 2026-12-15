// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "voxmd",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure Swift domain layer: models, protocols, pipeline. No C or platform APIs.
        .target(name: "VoxMDCore"),
        .testTarget(name: "VoxMDCoreTests", dependencies: ["VoxMDCore"]),
    ]
)
