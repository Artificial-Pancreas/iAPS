// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "Oref",
    platforms: [.iOS("17.6"), .macOS(.v14)],
    products: [
        .library(name: "OrefModels", targets: ["OrefModels"]),
        .library(name: "OrefEngine", targets: ["OrefEngine"])
    ],
    targets: [
        .target(name: "OrefModels"),
        .target(name: "OrefEngine", dependencies: ["OrefModels"]),
        .testTarget(
            name: "OrefTests",
            dependencies: ["OrefEngine"],
            resources: [.copy("Fixtures")]
        )
    ]
)
