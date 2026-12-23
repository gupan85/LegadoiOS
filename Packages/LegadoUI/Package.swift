// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LegadoUI",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "LegadoUI", targets: ["LegadoUI"])
    ],
    dependencies: [
        .package(path: "../LegadoCore")
    ],
    targets: [
        .target(name: "LegadoUI", dependencies: ["LegadoCore"]),
        .testTarget(name: "LegadoUITests", dependencies: ["LegadoUI", "LegadoCore"])
    ]
)
