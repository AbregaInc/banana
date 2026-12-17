// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VoiceVocab",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "FluidAudio", traits: [])],
    targets: [
        .executableTarget(
            name: "VoiceVocab",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: [
                .define("BANANA_FEATURE_VOICE"),
                .define("BANANA_PUBLIC"),
                .swiftLanguageMode(.v5),
            ]
        )
    ]
)
