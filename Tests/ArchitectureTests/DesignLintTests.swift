// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// D-102 automated repository lint gates:
/// - Clean-room LGPL-3.0-or-later only (zero GPL headers anywhere in `Sources/`)
/// - tvOS 26 SDK Metal HDR10 API compliance (`preferredDynamicRange` / `toneMapMode`,
///   never unguarded `wantsExtendedDynamicRangeContent` / `edrMetadata` on tvOS)
/// - `PictureMetalUIView` enforces double-buffering (`maximumDrawableCount = 2`).
final class DesignLintTests: XCTestCase {

    func testSourcesContainZeroGplLicenseHeaders() throws {
        let root = RepoFiles.root.appendingPathComponent("Sources")
        let files = collectSourceFiles(under: root)
        XCTAssertGreaterThan(files.count, 50)
        for file in files {
            let source = try RepoFiles.read(file)
            XCTAssertFalse(
                source.contains("SPDX-License-Identifier: GPL"),
                "\(file) must remain clean-room LGPL-3.0-or-later, never GPL"
            )
        }
    }

    private func collectSourceFiles(under directory: URL) -> [String] {
        let allowedExtensions: Set = ["swift", "c", "h"]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return [] }
        let prefix = RepoFiles.root.path + "/"
        var out: [String] = []
        for case let url as URL in enumerator where allowedExtensions.contains(url.pathExtension) {
            if url.path.hasPrefix(prefix) {
                out.append(String(url.path.dropFirst(prefix.count)))
            }
        }
        return out.sorted()
    }

    func testTvOsHdrMetalSurfaceGuardsIosOnlyEdrProperties() throws {
        let renderer = try RepoFiles.read("Sources/DishSharedUI/Picture/PictureMetalRenderer.swift")
        XCTAssertTrue(renderer.contains("layer.preferredDynamicRange ="), "Must configure tvOS/iOS 26 preferredDynamicRange")
        XCTAssertTrue(renderer.contains("layer.toneMapMode ="), "Must configure toneMapMode for PQ pass-through")
        XCTAssertTrue(renderer.contains("#if !os(tvOS)"), "Must guard iOS-only wantsExtendedDynamicRangeContent / edrMetadata")

        let surface = try RepoFiles.read("Sources/DishSharedUI/Picture/PictureSurfaceView.swift")
        XCTAssertTrue(surface.contains("metalLayer.maximumDrawableCount = 2"), "Swapchain must cap at 2 drawables for minimum latency")
    }
}
