// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "MactoolsDeveloperTools",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ScrollProbeTest", targets: ["ScrollProbeTest"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0")
    ],
    targets: [
        .target(name: "AppStorageCore", path: "Mactools/Stores"),
        .testTarget(name: "AppStorageCoreTests", dependencies: ["AppStorageCore"], path: "Tests/AppStorageCoreTests"),
        .target(
            name: "ScrollProbeCore",
            path: "Mactools/Services",
            exclude: [
                "KeychainService.swift",
                "LLMClient.swift",
                "LLMProviderStore.swift",
                "OCRManager.swift",
                "ScreenCaptureScreenshotService.swift",
                "SnapzyScrollingCaptureController.swift",
                "ScrollabilityProbeService.swift"
            ],
            sources: ["ScrollProbeCore.swift", "SnapzyScrollingCaptureStitcher.swift"]
        ),
        .executableTarget(
            name: "ScrollProbeTest",
            dependencies: [
                "ScrollProbeCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ],
            path: "Tools/ScrollProbeTest"
        ),
        .testTarget(
            name: "ScrollProbeCoreTests",
            dependencies: ["ScrollProbeCore"],
            path: "Tests/ScrollProbeCoreTests"
        )
    ]
)
