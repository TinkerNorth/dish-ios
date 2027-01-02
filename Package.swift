// swift-tools-version:6.2
// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import PackageDescription

/// Every target treats warnings as errors (CONTRIBUTING.md, "Zero warnings").
let warningsAreErrors: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "Dish",
    defaultLocalization: "en",
    platforms: [.iOS(.v26), .tvOS(.v26)],
    products: [
        // The iOS/iPadOS app links `Dish`; the Apple TV app links `DishTV`;
        // lower modules stay independently linkable on both platforms.
        .library(name: "Dish", targets: ["Dish"]),
        .library(name: "DishTV", targets: ["DishTV"]),
        .library(name: "DishSharedUI", targets: ["DishSharedUI"]),
        .library(name: "DishTokens", targets: ["DishTokens"]),
        .library(name: "DishEngine", targets: ["DishEngine"]),
        .library(name: "DishCore", targets: ["DishCore"]),
        .library(name: "DishKernel", targets: ["DishKernel"])
    ],
    targets: [
        // Lightweight C99 SIMD GF(2^8) parity kernels (ARM64 NEON / x86-64 SSSE3)
        // and Mach real-time thread policy helper (zero third-party dependencies).
        .target(
            name: "CDishSimd",
            path: "Sources/CDishSimd",
            publicHeadersPath: "include"
        ),
        // The pure core: the reducers and the wire. Foundation + CDishSimd only.
        .target(
            name: "DishCore",
            dependencies: ["CDishSimd"],
            path: "Sources/DishCore",
            resources: [.copy("Resources/controllers-v1")],
            swiftSettings: warningsAreErrors
        ),
        // The dataflow primitives the engine's stores are built on.
        // Foundation + Observation only.
        .target(
            name: "DishKernel",
            path: "Sources/DishKernel",
            swiftSettings: warningsAreErrors
        ),
        // The headless engine: stores, sockets, media/Moonlight pipelines,
        // and composition root. No SwiftUI or UIKit.
        .target(
            name: "DishEngine",
            dependencies: ["DishCore", "DishKernel", "CDishSimd"],
            path: "Sources/DishEngine",
            swiftSettings: warningsAreErrors
        ),
        // Generated Dish 1.0 design tokens (copied verbatim from dish-design).
        .target(
            name: "DishTokens",
            path: "Sources/DishTokens",
            swiftSettings: warningsAreErrors
        ),
        // Shared cross-platform (iOS 26 + tvOS 26) UI primitives: L10n &
        // resources, DishTheme, DishLinks, CachedFormatters, and the off-main
        // RT HDR10 Metal PictureSurfaceView.
        .target(
            name: "DishSharedUI",
            dependencies: ["DishEngine", "DishCore", "DishKernel", "DishTokens", "CDishSimd"],
            path: "Sources/DishSharedUI",
            resources: [.process("Resources")],
            swiftSettings: warningsAreErrors
        ),
        // The iOS/iPadOS SwiftUI projection: scene, shell, pages, and touch play surfaces.
        .target(
            name: "Dish",
            dependencies: ["DishSharedUI", "DishEngine", "DishCore", "DishKernel", "DishTokens"],
            path: "Sources/Dish",
            swiftSettings: warningsAreErrors
        ),
        // Native 10-foot Apple TV (tvOS 26+) SwiftUI projection: top floating TabView,
        // Focus Engine Play Lanes, GCEventViewController input isolation, AVDisplayCriteria,
        // TVPairSheet, TVLinkQRModal, and Top Shelf snapshot writer.
        .target(
            name: "DishTV",
            dependencies: ["DishSharedUI", "DishEngine", "DishCore", "DishKernel", "DishTokens"],
            path: "Sources/DishTV",
            swiftSettings: warningsAreErrors
        ),
        // Shared helpers every test target can import without duplicating
        // wait loops across suites. Imports Foundation only.
        .target(
            name: "DishTestSupport",
            path: "Tests/Support/DishTestSupport",
            swiftSettings: warningsAreErrors
        ),
        .testTarget(
            name: "DishCoreTests",
            dependencies: ["DishCore"],
            path: "Tests/DishCoreTests",
            exclude: ["Fixtures"],
            swiftSettings: warningsAreErrors
        ),
        .testTarget(
            name: "DishKernelTests",
            dependencies: ["DishKernel"],
            path: "Tests/DishKernelTests",
            swiftSettings: warningsAreErrors
        ),
        .testTarget(
            name: "DishEngineTests",
            dependencies: ["DishCore", "DishEngine", "DishKernel", "DishTestSupport"],
            path: "Tests/DishEngineTests",
            exclude: ["Fixtures"],
            swiftSettings: warningsAreErrors
        ),
        .testTarget(
            name: "DishTests",
            dependencies: ["Dish", "DishSharedUI", "DishCore", "DishEngine", "DishTokens", "DishTestSupport"],
            path: "Tests/DishTests",
            swiftSettings: warningsAreErrors
        ),
        .testTarget(
            name: "DishTVTests",
            dependencies: ["DishTV", "DishSharedUI", "DishCore", "DishEngine", "DishTokens", "DishTestSupport"],
            path: "Tests/DishTVTests",
            swiftSettings: warningsAreErrors
        ),
        // The repository's rules, read from the tree: imports, the package
        // graph, headers, theme tokens, view purity, localization.
        .testTarget(
            name: "ArchitectureTests",
            path: "Tests/ArchitectureTests",
            exclude: ["Fixtures"],
            swiftSettings: warningsAreErrors
        )
    ],
    swiftLanguageModes: [.v6]
)
