// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LegadoCore",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "LegadoCore", targets: ["LegadoCore"])
    ],
    targets: [
        .target(name: "LegadoCore"),
        .testTarget(name: "LegadoCoreTests", dependencies: ["LegadoCore"])
    ]
)
