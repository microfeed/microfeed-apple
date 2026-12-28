// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MicrofeedCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "MicrofeedCore", targets: ["MicrofeedCore"])],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "MicrofeedCore", dependencies: ["CSQLite"]),
        .testTarget(name: "MicrofeedCoreTests", dependencies: ["MicrofeedCore"])
    ],
    swiftLanguageModes: [.v5]
)
