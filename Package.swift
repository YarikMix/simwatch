// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SimWatch",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SimWatchCore", targets: ["SimWatchCore"]),
        .executable(name: "SimWatch", targets: ["SimWatch"])
    ],
    targets: [
        .target(name: "SimWatchCore"),
        .executableTarget(name: "SimWatch", dependencies: ["SimWatchCore"], resources: [.process("Resources")]),
        .testTarget(name: "SimWatchCoreTests", dependencies: ["SimWatchCore"]),
        .testTarget(name: "SimWatchTests", dependencies: ["SimWatch", "SimWatchCore"])
    ]
)
