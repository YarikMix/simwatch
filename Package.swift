// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SimWatch",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SimWatchCore", targets: ["SimWatchCore"])],
    targets: [
        .target(name: "SimWatchCore"),
        .testTarget(name: "SimWatchCoreTests", dependencies: ["SimWatchCore"])
    ]
)
