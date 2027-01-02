// swift-tools-version: 6.0
// BoostCore keeps the Swift 5 language mode the upstream sources were written for.

import PackageDescription

let package = Package(
    name: "Boost",
    platforms: [.iOS("17.6"), .macOS(.v14)],
    products: [
        .library(name: "BoostCore", targets: ["BoostCore"]),
        .library(name: "BoostIAPS", targets: ["BoostIAPS"])
    ],
    dependencies: [
        .package(path: "../Oref")
    ],
    targets: [
        .target(
            name: "BoostCore",
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "BoostIAPS",
            dependencies: [
                "BoostCore",
                .product(name: "OrefModels", package: "Oref"),
                .product(name: "OrefCore", package: "Oref"),
                .product(name: "OrefIAPS", package: "Oref")
            ]
        ),
        .testTarget(
            name: "BoostCoreTests",
            dependencies: ["BoostCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "BoostIAPSTests",
            dependencies: [
                "BoostIAPS",
                "BoostCore",
                .product(name: "OrefModels", package: "Oref"),
                .product(name: "OrefCore", package: "Oref")
            ]
        )
    ]
)
