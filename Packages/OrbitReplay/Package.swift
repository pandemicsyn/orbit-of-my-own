// swift-tools-version: 6.0

import PackageDescription

// Developer-only replay tooling. Nothing in the Mac app links this package.
//
// The engine defaults to the SpaceTraderKit checkout beside it. Point
// ORBIT_REPLAY_ENGINE at another SpaceTraderKit directory (for example a
// `git archive` of an earlier release) to build the same replay tool
// against that engine. Use a separate `--scratch-path` per engine.
let engine = Context.environment["ORBIT_REPLAY_ENGINE"] ?? "../SpaceTraderKit"

let package = Package(
    name: "OrbitReplay",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "OrbitReplay", targets: ["OrbitReplay"]),
        .executable(name: "orbit-replay", targets: ["orbit-replay"]),
    ],
    dependencies: [
        .package(name: "SpaceTraderKit", path: engine),
    ],
    targets: [
        .target(
            name: "OrbitReplay",
            dependencies: [
                .product(name: "GameCore", package: "SpaceTraderKit"),
                .product(name: "GameContent", package: "SpaceTraderKit"),
                .product(name: "GamePersistence", package: "SpaceTraderKit"),
                .product(name: "OrbitalMechanics", package: "SpaceTraderKit"),
            ]
        ),
        .executableTarget(
            name: "orbit-replay",
            dependencies: ["OrbitReplay"]
        ),
        .testTarget(
            name: "OrbitReplayTests",
            dependencies: ["OrbitReplay"]
        ),
    ]
)
