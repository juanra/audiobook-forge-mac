// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AudiobookForge",
    // macOS 26 is the first release with the async AVAssetReader/AVAssetWriter
    // API and with Liquid Glass, which the interface will use.
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ForgeEngine", targets: ["ForgeEngine"]),
        .library(name: "ForgeModel", targets: ["ForgeModel"]),
    ],
    targets: [
        .target(name: "ForgeEngine"),
        // What the app does, without its views or its texts.
        .target(name: "ForgeModel", dependencies: ["ForgeEngine"]),
        .executableTarget(name: "forge-run", dependencies: ["ForgeEngine"]),
        .testTarget(name: "ForgeEngineTests", dependencies: ["ForgeEngine"]),
        .testTarget(name: "ForgeModelTests", dependencies: ["ForgeModel"]),
    ]
)
