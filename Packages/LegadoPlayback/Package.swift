// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LegadoPlayback",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "LegadoPlayback", targets: ["LegadoPlayback"])
    ],
    dependencies: [
        .package(path: "../LegadoCore"),
        .package(path: "../LegadoNetwork"),
        .package(path: "../LegadoRuleEngine")
    ],
    targets: [
        .target(
            name: "LegadoPlayback",
            dependencies: ["LegadoCore", "LegadoNetwork", "LegadoRuleEngine"]
        ),
        .testTarget(
            name: "LegadoPlaybackTests",
            dependencies: ["LegadoPlayback", "LegadoCore", "LegadoNetwork", "LegadoRuleEngine"],
            path: "Tests/LegadoPlaybackTests"
        )
    ]
)
