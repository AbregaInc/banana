// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "MessagingSpike",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "BananaIMessage", targets: ["BananaIMessage"]),
        .library(name: "BananaWhatsApp", targets: ["BananaWhatsApp"]),
        .executable(name: "messaging-spike", targets: ["MessagingSpike"])
    ],
    dependencies: [
        .package(url: "https://github.com/beeper/platform-imessage.git", exact: "0.26.5")
    ],
    targets: [
        .target(name: "BananaIMessage", dependencies: [.product(name: "IMessage", package: "platform-imessage")]),
        .target(name: "BananaWhatsApp"),
        .target(name: "LocalMessageDraft", dependencies: ["BananaWhatsApp"]),
        .executableTarget(name: "MessagingSpike", dependencies: ["BananaIMessage", "BananaWhatsApp", "LocalMessageDraft"]),
        .testTarget(name: "MessagingTests", dependencies: ["BananaIMessage", "BananaWhatsApp", "LocalMessageDraft"])
    ])
