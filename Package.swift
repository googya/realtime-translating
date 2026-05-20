// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RealtimeTranslating",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "RealtimeTranslating", targets: ["RealtimeTranslating"])
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit", from: "0.10.0")
    ],
    targets: [
        .executableTarget(
            name: "RealtimeTranslating",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit")
            ],
            path: "Sources/RealtimeTranslating",
            resources: [
                .process("Resources")
            ]
        )
    ]
)
