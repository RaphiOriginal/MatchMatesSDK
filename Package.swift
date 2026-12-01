// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MatchMatesSDK",
    platforms: [.iOS(.v17), .macOS(.v14), .watchOS(.v10)],
    products: [
        .library(name: "MatchMatesSDK", targets: ["MatchMatesSDK"]),
        .library(name: "MatchMatesMock", targets: ["MatchMatesMock"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.7.0"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", from: "1.0.2"),
        .package(url: "https://github.com/apple/swift-http-types", from: "1.0.0"),
    ],
    targets: [
        // Low-level client generated from openapi.yaml.
        // Regenerate with Scripts/generate.sh after changing the contract;
        // the generated code is committed so SDK consumers need no build plugin.
        .target(
            name: "MatchMatesAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
            ],
            exclude: ["openapi.yaml", "openapi-generator-config.yaml"]
        ),
        .target(
            name: "MatchMatesSDK",
            dependencies: [
                "MatchMatesAPI",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ],
            // Privacy manifest; Xcode merges it into the app's privacy report.
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .target(
            name: "MatchMatesMock",
            dependencies: [
                "MatchMatesSDK",
                "MatchMatesAPI",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),
        .testTarget(
            name: "MatchMatesSDKTests",
            dependencies: ["MatchMatesSDK", "MatchMatesMock"],
            // Shared contract fixtures; refresh with Scripts/fetch-fixtures.sh.
            resources: [.copy("Fixtures")]
        ),
    ]
)
