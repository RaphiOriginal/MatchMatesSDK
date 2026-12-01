// swift-tools-version: 6.0
// Tool-only package so the generator is not a dependency of SDK consumers.
import PackageDescription

let package = Package(
    name: "Generator",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-generator", from: "1.6.0"),
    ]
)
