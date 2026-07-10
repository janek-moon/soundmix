// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SoundMix",
    platforms: [
        .macOS("14.4"),
    ],
    targets: [
        .executableTarget(
            name: "SoundMix",
            path: "Sources/SoundMix"
        ),
    ]
)
