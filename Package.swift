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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        .target(name: "JiffyCore", path: "Sources/JiffyCore"),
        .target(name: "JiffyCapture", dependencies: ["JiffyCore"], path: "Sources/JiffyCapture"),
        .executableTarget(
            name: "Jiffy",
            dependencies: ["JiffyCore", "JiffyCapture", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Jiffy",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .executableTarget(name: "JiffyCLI", dependencies: ["JiffyCore", "JiffyCapture"], path: "Sources/JiffyCLI"),
        .testTarget(name: "JiffyCoreTests", dependencies: ["JiffyCore"], path: "Tests/JiffyCoreTests"),
    ]
)
