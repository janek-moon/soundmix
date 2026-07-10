// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SoundMix",
    platforms: [
        .macOS("14.4"),
    ],
    products: [
        .executable(name: "SoundMix", targets: ["SoundMix"]),
    ],
    targets: [
        .executableTarget(
            name: "SoundMix",
            path: "Sources/SoundMix"
        ),
        .testTarget(
            name: "SoundMixTests",
            dependencies: ["SoundMix"],
            path: "Tests/SoundMixTests"
        ),
    ]
)
