// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "ReviewCore", platforms: [.macOS(.v15)], targets: [
    .target(name: "ReviewCore", path: "Sources/Core"),
    .testTarget(name: "ReviewCoreTests", dependencies: ["ReviewCore"], path: "Tests")
])
