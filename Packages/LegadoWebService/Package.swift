// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LegadoWebService",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "LegadoWebService", targets: ["LegadoWebService"])
    ],
    dependencies: [
        .package(path: "../LegadoCore"),
        .package(path: "../LegadoNetwork"),
        .package(path: "../LegadoRuleEngine"),
        .package(path: "../LegadoStorage")
    ],
    targets: [
        .target(
            name: "LegadoWebService",
            dependencies: ["LegadoCore", "LegadoNetwork", "LegadoRuleEngine", "LegadoStorage"],
            resources: [
                .copy("Resources/api.md"),
                .copy("Resources/help"),
                .copy("Resources/web")
            ]
        ),
        .testTarget(
            name: "LegadoWebServiceTests",
            dependencies: ["LegadoWebService", "LegadoCore", "LegadoNetwork", "LegadoRuleEngine", "LegadoStorage"],
            path: "Tests/LegadoWebServiceTests"
        )
    ]
)
