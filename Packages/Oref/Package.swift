// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "Oref",
    platforms: [.iOS("17.6"), .macOS(.v14)],
    products: [
        .library(name: "OrefModels", targets: ["OrefModels"]),
        .library(name: "OrefCore", targets: ["OrefCore"]),
        .library(name: "OrefIAPS", targets: ["OrefIAPS"])
    ],
    targets: [
        .target(name: "OrefModels"),
        .target(name: "OrefCore", dependencies: ["OrefModels"]),
        .target(name: "OrefIAPS", dependencies: ["OrefCore", "OrefModels"]),
        .testTarget(
            name: "OrefTests",
            dependencies: ["OrefIAPS", "OrefCore", "OrefModels"],
            resources: [.copy("Fixtures")]
        )
    ]
)
