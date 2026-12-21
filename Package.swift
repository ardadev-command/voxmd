// swift-tools-version: 6.2
import PackageDescription

// Where Scripts/build-whisper.sh installs the static whisper.cpp libraries. Only used with `--traits Whisper`.
let whisperPrefix = "\(Context.packageDirectory)/Vendor/build/whisper"
let whisper: Set<String> = ["Whisper"]

let package = Package(
    name: "voxmd",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "voxmd", targets: ["voxmd"]),
    ],
    traits: [
        .trait(name: "Whisper", description: "Local speech-to-text with whisper.cpp (run Scripts/build-whisper.sh first)"),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-log", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
        .package(url: "https://github.com/LebJe/TOMLKit", from: "0.6.0"),
        .package(url: "https://github.com/swift-server/async-http-client", from: "1.30.0"),
        .package(url: "https://github.com/apple/swift-nio", from: "2.80.0"),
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

        // Small HTTP abstraction shared by the LLM client and the remote transcriber.
        .target(
            name: "VoxMDHTTP",
            dependencies: [
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ]
        ),

        // Organizer backed by any OpenAI-compatible chat completions endpoint.
        .target(name: "VoxMDLLM", dependencies: ["VoxMDCore", "VoxMDHTTP"]),
        .testTarget(name: "VoxMDLLMTests", dependencies: ["VoxMDLLM", "VoxMDHTTP", "VoxMDCore"]),

        // Speech to text: whisper.cpp in-process, or a remote OpenAI-compatible server.
        .systemLibrary(name: "CWhisper"),
        .target(
            name: "VoxMDWhisper",
            dependencies: [
                "VoxMDCore", "VoxMDHTTP",
                .target(name: "CWhisper", condition: .when(traits: whisper)),
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(whisperPrefix)/lib"], .when(traits: whisper)),
                // Order matters for static linking: dependents before their dependencies.
                .linkedLibrary("whisper", .when(traits: whisper)),
                .linkedLibrary("ggml", .when(traits: whisper)),
                .linkedLibrary("ggml-metal", .when(platforms: [.macOS], traits: whisper)),
                .linkedLibrary("ggml-blas", .when(platforms: [.macOS], traits: whisper)),
                .linkedLibrary("ggml-cpu", .when(traits: whisper)),
                .linkedLibrary("ggml-base", .when(traits: whisper)),
                .linkedLibrary("c++", .when(platforms: [.macOS], traits: whisper)),
                .linkedLibrary("stdc++", .when(platforms: [.linux], traits: whisper)),
                .linkedLibrary("m", .when(platforms: [.linux], traits: whisper)),
                .linkedFramework("Accelerate", .when(platforms: [.macOS], traits: whisper)),
                .linkedFramework("Foundation", .when(platforms: [.macOS], traits: whisper)),
                .linkedFramework("Metal", .when(platforms: [.macOS], traits: whisper)),
                .linkedFramework("MetalKit", .when(platforms: [.macOS], traits: whisper)),
            ]
        ),
        .testTarget(name: "VoxMDWhisperTests", dependencies: ["VoxMDWhisper", "VoxMDHTTP", "VoxMDCore"]),

        // TOML configuration: typed model, defaults, validation and platform paths.
        .target(
            name: "VoxMDConfig",
            dependencies: [.product(name: "TOMLKit", package: "TOMLKit")]
        ),
        .testTarget(name: "VoxMDConfigTests", dependencies: ["VoxMDConfig"]),

        // Microphone capture: miniaudio behind a small C shim.
        .target(
            name: "CMiniaudio",
            cSettings: [.define("MA_NO_RUNTIME_LINKING", .when(platforms: [.macOS]))],
            linkerSettings: [
                .linkedFramework("CoreFoundation", .when(platforms: [.macOS])),
                .linkedFramework("CoreAudio", .when(platforms: [.macOS])),
                .linkedFramework("AudioToolbox", .when(platforms: [.macOS])),
                .linkedLibrary("m", .when(platforms: [.linux])),
                .linkedLibrary("pthread", .when(platforms: [.linux])),
                .linkedLibrary("dl", .when(platforms: [.linux])),
            ]
        ),
        .target(name: "VoxMDAudio", dependencies: ["VoxMDCore", "CMiniaudio"]),
        .testTarget(name: "VoxMDAudioTests", dependencies: ["VoxMDAudio", "VoxMDCore"]),

        // A small D-Bus client for the desktop portal. Pure Swift over Unix sockets.
        .target(name: "VoxMDDBus"),
        // A message bus inside the test process.
        .target(name: "DBusTestSupport", dependencies: ["VoxMDDBus"], path: "Tests/DBusTestSupport"),
        .testTarget(name: "VoxMDDBusTests", dependencies: ["VoxMDDBus", "DBusTestSupport"]),

        // evdev ioctls for the Linux hotkey. The C code is empty on other platforms.
        .target(name: "CInputShim"),

        // Global hotkey, control socket, permission checks and user feedback. The macOS and Linux halves sit
        // behind `#if os(...)`; the rest is pure Swift.
        .target(
            name: "VoxMDPlatform",
            dependencies: [
                "VoxMDCore", "VoxMDDBus",
                .target(name: "CInputShim", condition: .when(platforms: [.linux])),
            ]
        ),
        .testTarget(name: "VoxMDPlatformTests", dependencies: ["VoxMDPlatform", "VoxMDCore", "VoxMDDBus", "DBusTestSupport"]),

        // Command-line entry point.
        .executableTarget(
            name: "voxmd",
            dependencies: [
                "VoxMDAudio", "VoxMDConfig", "VoxMDCore", "VoxMDLLM", "VoxMDPlatform", "VoxMDStore", "VoxMDWhisper",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
    ]
)
