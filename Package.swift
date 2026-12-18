// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FlipKey",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "FlipKeyCore"),
        .testTarget(name: "FlipKeyCoreTests", dependencies: ["FlipKeyCore"], path: "tests/FlipKeyCoreTests")
    ]
)
