// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SSD Sentinel",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "ssd-sentinel", targets: ["SentinelCLI"])],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "CProcess"),
        .target(name: "SentinelCore", dependencies: ["CSQLite", "CProcess"]),
        .executableTarget(name: "SentinelCLI", dependencies: ["SentinelCore"]),
        .testTarget(name: "SentinelCoreTests", dependencies: ["SentinelCore"])
    ]
)
