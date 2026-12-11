// swift-tools-version: 6.2

//===----------------------------------------------------------------------===//
//
// This source file is part of the asroutes project.
//
// Copyright (c) 2026 Craig A. Munro
//
// Licensed under the Apache License, Version 2.0.
// See the LICENSE file for details.
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import PackageDescription

let package = Package(
    name: "asroutes",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "asroutes", targets: ["ASRoutesExecutable"])],
    dependencies: [
        // CHANGE: Accept patch releases without opting into a potentially breaking pre-1.0 minor release.
        .package(
            url: "https://github.com/RouteObjects/swift-irrd-client.git",
            .upToNextMinor(from: "0.2.0")
        ),
        .package(
            url: "https://github.com/RouteObjects/swift-cidr.git",
            .upToNextMinor(from: "0.11.0")
        ),
        .package(
            url: "https://github.com/apple/swift-nio.git",
            .upToNextMajor(from: "2.100.0")
        ),
        .package(
            url: "https://github.com/apple/swift-argument-parser",
            .upToNextMajor(from: "1.7.0")
        ),
    ],
    targets: [
        // Keep command behavior in an importable target so Xcode can build its tests;
        // the separately named executable target below now owns only process startup.
        .target(
            name: "ASRoutesCLI",
            dependencies: [
                .product(name: "IRRdClient", package: "swift-irrd-client"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "CIDR", package: "swift-cidr"),
            ],
            path: "Sources/ASRoutesCLI"
        ),
        .executableTarget(
            name: "ASRoutesExecutable",
            dependencies: ["ASRoutesCLI"],
            // Keep process startup separate so ASRoutesCLI remains an importable,
            // testable module in both SwiftPM and Xcode.
            path: "Sources/ASRoutesExecutable"
        ),
        .testTarget(
            name: "ASRoutesCLITests",
            dependencies: [
                "ASRoutesCLI",
                .product(name: "IRRdClient", package: "swift-irrd-client"),
                .product(name: "CIDR", package: "swift-cidr"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ],
            path: "Tests/ASRoutesCLITests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
