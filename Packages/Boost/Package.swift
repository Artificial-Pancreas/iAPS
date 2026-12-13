// swift-tools-version: 6.0
// BoostCore keeps the Swift 5 language mode the upstream sources were written for.

import PackageDescription

let package = Package(
    name: "Boost",
    platforms: [.iOS("17.6"), .macOS(.v14)],
    products: [
        .library(name: "BoostCore", targets: ["BoostCore"])
    ],
    targets: [
        .target(
            name: "BoostCore",
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "BoostCoreTests",
            dependencies: ["BoostCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
