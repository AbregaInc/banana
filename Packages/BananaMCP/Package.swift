// swift-tools-version: 6.2.3
import PackageDescription

let package = Package(
    name: "BananaMCP",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "BananaMCP", targets: ["BananaMCP"])],
    dependencies: [.package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "1.0.0")],
    targets: [
        .target(name: "BananaMCP", dependencies: [.product(name: "MCP", package: "swift-sdk")]),
        .testTarget(name: "BananaMCPTests", dependencies: ["BananaMCP"])
    ]
)
