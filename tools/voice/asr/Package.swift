// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VoiceEval",
    platforms: [.macOS(.v26), .iOS(.v26)],
    dependencies: [.package(path: "FluidAudio", traits: ["Diarizer"])],
    targets: [
        .executableTarget(name: "VoiceEval", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")])
    ])
