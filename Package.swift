// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Writewake",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "writewake", targets: ["SentinelCLI"]),
               .executable(name: "ssd-sentinel", targets: ["SentinelCLI"])],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "CProcess"),
        .target(name: "SentinelCore", dependencies: ["CSQLite", "CProcess"]),
        .executableTarget(name: "SentinelCLI", dependencies: ["SentinelCore"]),
        .testTarget(name: "SentinelCoreTests", dependencies: ["SentinelCore"])
    ]
)
