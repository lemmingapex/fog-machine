// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "fog-machine",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "FogMachine", targets: ["FogMachine"]),
        .library(name: "FogTerrain", targets: ["FogTerrain"]),
        .library(name: "FogTools", targets: ["FogTools"]),
        .executable(name: "fog", targets: ["fog"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0")
    ],
    targets: [
        .target(name: "FogMachine"),
        .target(name: "FogTerrain"),
        .target(name: "FogTools", dependencies: ["FogMachine", "FogTerrain"]),
        .executableTarget(
            name: "fog",
            dependencies: [
                "FogMachine", "FogTerrain", "FogTools",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(name: "HelloFog", dependencies: ["FogMachine"], path: "Examples/HelloFog"),
        .testTarget(name: "FogMachineTests", dependencies: ["FogMachine"]),
        .testTarget(name: "FogTerrainTests", dependencies: ["FogTerrain"]),
        .testTarget(name: "FogToolsTests", dependencies: ["FogTools", "FogMachine", "FogTerrain"]),
    ],
    swiftLanguageModes: [.v6]
)
