// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DictationApp",
    platforms: [.macOS("26.0")],
    dependencies: [
        // The On-device setup's speech model (Qwen3-ASR on MLX). Pinned: MLX model code changes often.
        .package(url: "https://github.com/Blaizzy/mlx-audio-swift", revision: "244458d"),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", .upToNextMajor(from: "0.30.6")),
        .package(url: "https://github.com/huggingface/swift-huggingface.git", .upToNextMajor(from: "0.8.1")),
        // App updates from GitHub Releases (Update/).
        .package(url: "https://github.com/sparkle-project/Sparkle", .upToNextMajor(from: "2.10.1")),
    ],
    targets: [
        // All app code lives in the library so tests can import it.
        .target(
            name: "DictationKit",
            dependencies: [
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLX", package: "mlx-swift"),
                // The experimental Cohere Transcribe Nano port (Speech/CohereNano).
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            // Command mode's instructions for writing a new command ("create") and fixing one ("fix");
            // the judge's for labelling your fixes (bench/suite.py edits reads the same file); Read Aloud's for cleaning text up for listening.
            resources: [.copy("Commands/WriteCommand.txt"), .copy("Commands/FixCommand.txt"), .copy("Vocabulary/JudgeFixes.txt"),
                        .copy("ReadAloud/CleanForSpeech.txt")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                // Apple Intelligence is optional at runtime (AI polish falls back to raw text).
                .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"]),
            ]
        ),
        .executableTarget(
            name: "DictationApp",
            dependencies: ["DictationKit"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            // build.sh puts Sparkle.framework in Contents/Frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        // Test support only: pins the accent colour AppKit draws snapshots with, at load time.
        .target(name: "TestColorPin", path: "Tests/TestColorPin"),
        .testTarget(
            name: "DictationKitTests",
            dependencies: ["DictationKit", "TestColorPin"],
            exclude: ["__Snapshots__"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
