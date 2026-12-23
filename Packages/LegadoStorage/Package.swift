// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LegadoStorage",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "LegadoStorage", targets: ["LegadoStorage"])
    ],
    dependencies: [
        .package(path: "../LegadoCore")
    ],
    targets: [
        .target(
            name: "LegadoStorage",
            dependencies: ["LegadoCore"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(name: "LegadoStorageTests", dependencies: ["LegadoStorage", "LegadoCore"])
    ]
)
