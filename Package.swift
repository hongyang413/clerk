// swift-tools-version: 6.2

import Foundation
import PackageDescription

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let enableNativeML = ProcessInfo.processInfo.environment["CLERK_ENABLE_NATIVE_ML"] == "1"

var packageDependencies: [Package.Dependency] = []
var workerKitDependencies: [Target.Dependency] = ["ClerkCore"]
var workerKitSwiftSettings: [SwiftSetting] = []

if enableNativeML {
    let vendorMlxAudioPath = packageRoot.appendingPathComponent("Vendor/mlx-audio-swift").path

    if FileManager.default.fileExists(atPath: vendorMlxAudioPath) {
        packageDependencies.append(.package(path: "Vendor/mlx-audio-swift"))
    } else {
        packageDependencies.append(.package(url: "https://github.com/Blaizzy/mlx-audio-swift.git", revision: "ea001a1087a813abd1d73d7267fb9f807bddb319"))
    }

    packageDependencies.append(
        .package(
            url: "https://github.com/argmaxinc/argmax-oss-swift.git",
            revision: "65e902c3126d23ee1c0bfe1bbecea5216b108a68"
        )
    )
    packageDependencies.append(.package(path: "Vendor/speech-swift"))

    workerKitDependencies.append(contentsOf: [
        .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
        .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
        .product(name: "SpeakerKit", package: "argmax-oss-swift"),
        .product(name: "SpeechVAD", package: "speech-swift"),
    ])
    workerKitSwiftSettings.append(.define("CLERK_ENABLE_NATIVE_ML"))
}

let package = Package(
    name: "Clerk",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "ClerkCore", targets: ["ClerkCore"]),
        .library(name: "ClerkMacPlatform", targets: ["ClerkMacPlatform"]),
        .library(name: "ClerkWorkerKit", targets: ["ClerkWorkerKit"]),
        .executable(name: "clerk-worker", targets: ["ClerkWorkerCLI"]),
        .executable(name: "Clerk", targets: ["ClerkApp"]),
    ],
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "ClerkCore",
            dependencies: [],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("CryptoKit"),
                .linkedFramework("Security"),
            ]
        ),
        .target(
            name: "ClerkMacPlatform",
            dependencies: ["ClerkCore"],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("AppKit"),
            ]
        ),
        .target(
            name: "ClerkWorkerKit",
            dependencies: workerKitDependencies,
            swiftSettings: workerKitSwiftSettings
        ),
        .executableTarget(
            name: "ClerkWorkerCLI",
            dependencies: ["ClerkWorkerKit", "ClerkCore"]
        ),
        .executableTarget(
            name: "ClerkApp",
            dependencies: ["ClerkCore", "ClerkMacPlatform", "ClerkWorkerKit"],
            resources: [
                .copy("Resources/AppIcon.png"),
            ],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
            ]
        ),
        .testTarget(
            name: "ClerkCoreTests",
            dependencies: ["ClerkCore"]
        ),
        .testTarget(
            name: "ClerkMacPlatformTests",
            dependencies: ["ClerkMacPlatform", "ClerkCore"]
        ),
        .testTarget(
            name: "ClerkWorkerKitTests",
            dependencies: ["ClerkWorkerKit", "ClerkCore"]
        ),
    ]
)
