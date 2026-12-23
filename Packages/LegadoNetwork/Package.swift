// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LegadoNetwork",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "LegadoNetwork", targets: ["LegadoNetwork"])
    ],
    dependencies: [
        .package(path: "../LegadoCore")
    ],
    targets: [
        .target(name: "LegadoNetwork", dependencies: ["LegadoCore"]),
        .testTarget(name: "LegadoNetworkTests", dependencies: ["LegadoNetwork", "LegadoCore"])
    ]
)
