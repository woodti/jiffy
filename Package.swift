// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Jiffy",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "JiffyCore", targets: ["JiffyCore"]),
        .executable(name: "Jiffy", targets: ["Jiffy"]),
        .executable(name: "jiffy-cli", targets: ["JiffyCLI"]),
    ],
    targets: [
        .target(name: "JiffyCore", path: "Sources/JiffyCore"),
        .target(name: "JiffyCapture", dependencies: ["JiffyCore"], path: "Sources/JiffyCapture"),
        .executableTarget(name: "Jiffy", dependencies: ["JiffyCore", "JiffyCapture"], path: "Sources/Jiffy"),
        .executableTarget(name: "JiffyCLI", dependencies: ["JiffyCore", "JiffyCapture"], path: "Sources/JiffyCLI"),
        .testTarget(name: "JiffyCoreTests", dependencies: ["JiffyCore"], path: "Tests/JiffyCoreTests"),
    ]
)
