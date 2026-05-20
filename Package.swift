// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RealtimeTranslating",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "RealtimeTranslating", targets: ["RealtimeTranslating"])
    ],
    targets: [
        .executableTarget(
            name: "RealtimeTranslating",
            path: "Sources/RealtimeTranslating",
            resources: [
                .process("Resources")
            ]
        )
    ]
)
