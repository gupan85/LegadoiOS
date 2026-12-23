// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LegadoRuleEngine",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "LegadoRuleEngine", targets: ["LegadoRuleEngine"])
    ],
    dependencies: [
        .package(path: "../LegadoCore"),
        .package(path: "../LegadoNetwork"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.8.7"),
        .package(url: "https://github.com/cezheng/Fuzi.git", from: "3.1.3"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19")
    ],
    targets: [
        .target(
            name: "LegadoRuleEngine",
            dependencies: [
                "LegadoCore", "LegadoNetwork",
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                .product(name: "Fuzi", package: "Fuzi"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "LegadoRuleEngineTests",
            dependencies: ["LegadoRuleEngine", "LegadoCore", "LegadoNetwork"],
            resources: [.copy("Fixtures")]
        )
    ]
)
