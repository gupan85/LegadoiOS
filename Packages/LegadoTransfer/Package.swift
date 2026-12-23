// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LegadoTransfer",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "LegadoTransfer", targets: ["LegadoTransfer"])
    ],
    dependencies: [
        .package(path: "../LegadoCore"),
        .package(path: "../LegadoStorage"),
        .package(path: "../LegadoNetwork"),
        .package(path: "../LegadoRuleEngine"),
        .package(path: "../LegadoReader")
    ],
    targets: [
        .target(
            name: "LegadoTransfer",
            dependencies: ["LegadoCore", "LegadoStorage", "LegadoNetwork", "LegadoRuleEngine", "LegadoReader"]
        ),
        .testTarget(
            name: "LegadoTransferTests",
            dependencies: ["LegadoTransfer", "LegadoCore", "LegadoStorage", "LegadoNetwork", "LegadoRuleEngine", "LegadoReader"],
            resources: [.copy("Fixtures")]
        )
    ]
)
