// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SpaceTraderKit",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "SpaceAudio", targets: ["SpaceAudio"]),
        .library(name: "OrbitalMechanics", targets: ["OrbitalMechanics"]),
        .library(name: "GameCore", targets: ["GameCore"]),
        .library(name: "GameContent", targets: ["GameContent"]),
        .library(name: "GamePersistence", targets: ["GamePersistence"]),
    ],
    targets: [
        .target(name: "SpaceAudio"),
        .testTarget(name: "SpaceAudioTests", dependencies: ["SpaceAudio"]),
        .target(name: "OrbitalMechanics"),
        .target(
            name: "GameCore",
            dependencies: ["OrbitalMechanics"]
        ),
        .target(
            name: "GameContent",
            dependencies: ["GameCore", "OrbitalMechanics"],
            resources: [.process("Resources")]
        ),
        .target(
            name: "GamePersistence",
            dependencies: ["GameCore"]
        ),
        .executableTarget(
            name: "EconomyReport",
            dependencies: ["GameCore", "GameContent", "GamePersistence", "OrbitalMechanics"]
        ),
        .testTarget(
            name: "OrbitalMechanicsTests",
            dependencies: ["OrbitalMechanics"]
        ),
        .testTarget(
            name: "GameCoreTests",
            dependencies: ["GameCore"]
        ),
        .testTarget(
            name: "GameContentTests",
            dependencies: ["GameContent", "GameCore"]
        ),
        .testTarget(
            name: "GamePersistenceTests",
            dependencies: ["GamePersistence", "GameContent"]
        ),
        .testTarget(
            name: "EconomyReportTests",
            dependencies: ["EconomyReport", "GameCore", "GameContent", "OrbitalMechanics"]
        ),
        .testTarget(
            name: "CoreLoopIntegrationTests",
            dependencies: [
                "OrbitalMechanics",
                "GameCore",
                "GameContent",
                "GamePersistence",
            ]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
