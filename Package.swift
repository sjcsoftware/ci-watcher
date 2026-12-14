// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CIWatcher",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CIWatcherCore", targets: ["CIWatcherCore"]),
        .executable(name: "CIWatcher", targets: ["CIWatcher"])
    ],
    targets: [
        .target(name: "CIWatcherCore"),
        .executableTarget(name: "CIWatcher", dependencies: ["CIWatcherCore"]),
        .testTarget(name: "CIWatcherCoreTests", dependencies: ["CIWatcherCore"])
    ]
)
