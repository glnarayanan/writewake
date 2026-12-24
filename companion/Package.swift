// swift-tools-version: 6.0
import PackageDescription

// The optional menu bar companion. It only reads history that the writewake watcher records.
// It is a separate package, so the command line tool builds and ships without it.
let package = Package(
    name: "WritewakeCompanion",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "writewake", path: "..")],
    targets: [
        .executableTarget(name: "WritewakeMenu", dependencies: [.product(name: "WritewakeCore", package: "writewake")]),
        .testTarget(name: "WritewakeMenuTests", dependencies: ["WritewakeMenu"])
    ]
)
