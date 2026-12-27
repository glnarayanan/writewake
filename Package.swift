// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Writewake",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "writewake", targets: ["WritewakeCLI"]),
        // The menu bar companion in companion/ reads history through this library.
        .library(name: "WritewakeCore", targets: ["WritewakeCore"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "CProcess"),
        .target(name: "WritewakeCore", dependencies: ["CSQLite", "CProcess"]),
        .executableTarget(name: "WritewakeCLI", dependencies: ["WritewakeCore"]),
        .testTarget(name: "WritewakeCoreTests", dependencies: ["WritewakeCore"]),
        .testTarget(name: "WritewakeCLITests", dependencies: ["WritewakeCLI", "WritewakeCore"])
    ]
)
