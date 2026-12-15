// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

final class PadLayoutMathTests: XCTestCase {

    private struct Viewport {
        let name: String
        let width: Double
        let height: Double
        let expectedMode: PadLayoutMode
        let expectsTabletBand: Bool
    }

    /// All 14 canonical phone, iPad, and Split-View viewports (plus inner
    /// safe-area-inset landscape phone bounds) from D-80.
    private static let viewports: [Viewport] = [
        Viewport(name: "iPad Split View 320x400", width: 320, height: 400, expectedMode: .upright, expectsTabletBand: false),
        Viewport(name: "iPad Split View 320x568", width: 320, height: 568, expectedMode: .upright, expectsTabletBand: false),
        Viewport(name: "iPhone SE portrait 375x667", width: 375, height: 667, expectedMode: .upright, expectsTabletBand: false),
        Viewport(name: "iPhone SE landscape 667x375", width: 667, height: 375, expectedMode: .landscape, expectsTabletBand: false),
        Viewport(name: "iPhone 16 portrait 393x852", width: 393, height: 852, expectedMode: .upright, expectsTabletBand: false),
        Viewport(name: "iPhone 16 landscape 852x393", width: 852, height: 393, expectedMode: .landscape, expectsTabletBand: false),
        Viewport(name: "iPhone 16 landscape safe 734x372", width: 734, height: 372, expectedMode: .landscape, expectsTabletBand: false),
        Viewport(name: "iPhone Pro Max portrait 430x932", width: 430, height: 932, expectedMode: .upright, expectsTabletBand: false),
        Viewport(name: "iPhone Pro Max landscape 932x430", width: 932, height: 430, expectedMode: .landscape, expectsTabletBand: false),
        Viewport(
            name: "iPhone Pro Max landscape safe 814x409",
            width: 814,
            height: 409,
            expectedMode: .landscape,
            expectsTabletBand: false
        ),
        Viewport(name: "iPad mini portrait 744x1133", width: 744, height: 1133, expectedMode: .upright, expectsTabletBand: true),
        Viewport(name: "iPad mini landscape 1133x744", width: 1133, height: 744, expectedMode: .landscape, expectsTabletBand: false),
        Viewport(name: "iPad 11 portrait 834x1194", width: 834, height: 1194, expectedMode: .upright, expectsTabletBand: true),
        Viewport(name: "iPad 11 landscape 1194x834", width: 1194, height: 834, expectedMode: .landscape, expectsTabletBand: false),
        Viewport(name: "iPad 13 portrait 1024x1366", width: 1024, height: 1366, expectedMode: .upright, expectsTabletBand: true),
        Viewport(name: "iPad 13 landscape 1366x1024", width: 1366, height: 1024, expectedMode: .landscape, expectsTabletBand: false)
    ]

    func testModeResolvesUprightWhenPortraitOrNarrowerThan560() {
        XCTAssertEqual(PadLayoutMode.resolve(width: 559, height: 400), .upright)
        XCTAssertEqual(PadLayoutMode.resolve(width: 560, height: 400), .landscape)
        XCTAssertEqual(PadLayoutMode.resolve(width: 600, height: 600), .landscape)
        XCTAssertEqual(PadLayoutMode.resolve(width: 600, height: 601), .upright)
        XCTAssertEqual(PadLayoutMode.upright.arrangeOrientation, .upright)
        XCTAssertEqual(PadLayoutMode.landscape.arrangeOrientation, .landscape)
    }

    func testZeroOverflowAndZeroPairwiseOverlapAcrossAll14Viewports() {
        let skinVariants: [(String, PadSkinFeatures)] = [
            ("Xbox", .xbox),
            ("DualSense", .dualSense)
        ]
        for viewport in Self.viewports {
            for (skinName, features) in skinVariants {
                assertViewportFitsCleanly(viewport, skinName: skinName, features: features)
            }
        }
    }

    private func assertViewportFitsCleanly(_ viewport: Viewport, skinName: String, features: PadSkinFeatures) {
        let spec = PadLayoutMath.compute(width: viewport.width, height: viewport.height, features: features)
        let label = "\(viewport.name) [\(skinName)]"
        XCTAssertEqual(spec.mode, viewport.expectedMode, label)
        if viewport.expectsTabletBand {
            XCTAssertEqual(spec.bandHeight, PadLayoutMath.tabletBandHeight, label)
            XCTAssertLessThan(spec.bandHeight ?? 0, viewport.height / 2, "\(label) band sits in lower half")
        } else {
            XCTAssertNil(spec.bandHeight, label)
        }
        let layoutHeight = spec.bandHeight ?? viewport.height
        XCTAssertLessThanOrEqual(spec.requiredWidth, viewport.width + 0.001, "\(label) width overflow")
        XCTAssertLessThanOrEqual(spec.requiredHeight, layoutHeight + 0.001, "\(label) height overflow")

        let frames = PadLayoutMath.resolveFrames(width: viewport.width, height: viewport.height, features: features, hasPill: true)
        XCTAssertGreaterThanOrEqual(frames.count, 13, label)
        for frame in frames {
            XCTAssertGreaterThan(frame.rect.width, 0, "\(label) \(frame.name) width")
            XCTAssertGreaterThan(frame.rect.height, 0, "\(label) \(frame.name) height")
            XCTAssertTrue(
                frame.rect.isInside(width: viewport.width, height: layoutHeight),
                "\(label) \(frame.name) \(frame.rect) escapes \(viewport.width)x\(layoutHeight)"
            )
        }
        for firstIdx in frames.indices {
            for secondIdx in frames.index(after: firstIdx) ..< frames.endIndex {
                let first = frames[firstIdx]
                let second = frames[secondIdx]
                XCTAssertFalse(
                    first.rect.intersects(second.rect),
                    "\(label) overlap: \(first.name) \(first.rect) intersects \(second.name) \(second.rect)"
                )
            }
        }
    }
}
