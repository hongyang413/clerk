// swift-tools-version: 5.10
import PackageDescription

// Clerk only needs the diarization-related products from speech-swift.
// Keeping this reduced manifest in-tree lets Clerk retain macOS 14 support
// without pulling unrelated chat, server, TTS, or capture targets.
let package = Package(
    name: "SpeechSwiftDiarization",
    platforms: [
        .macOS("14.0"),
    ],
    products: [
        .library(name: "AudioCommon", targets: ["AudioCommon"]),
        .library(name: "MLXCommon", targets: ["MLXCommon"]),
        .library(name: "SpeechVAD", targets: ["SpeechVAD"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.30.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.1.6"),
    ],
    targets: [
        .target(
            name: "AudioCommon",
            dependencies: [
                .product(name: "Hub", package: "swift-transformers"),
            ],
            exclude: [
                // Unrelated system capture and WAV writer helpers use APIs
                // newer than Clerk's macOS 14 deployment target.
                "SystemAudioTap.swift",
                "WAVWriter.swift",
            ]
        ),
        .target(
            name: "MLXCommon",
            dependencies: [
                "AudioCommon",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "MLXFFT", package: "mlx-swift"),
            ]
        ),
        .target(
            name: "SpeechVAD",
            dependencies: [
                "AudioCommon",
                "MLXCommon",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
            ]
        ),
    ]
)
