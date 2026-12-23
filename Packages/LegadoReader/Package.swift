// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LegadoReader",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "LegadoReader", targets: ["LegadoReader"])
    ],
    dependencies: [
        .package(path: "../LegadoCore")
    ],
    targets: [
        .target(name: "LegadoReader", dependencies: ["LegadoCore"]),
        .testTarget(name: "LegadoReaderTests", dependencies: ["LegadoReader", "LegadoCore"], path: "Tests/LegadoReaderTests")
    ]
)
