// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import DishTokens
import SwiftUI
import XCTest
@testable import Dish

/// What the scene reads of the window (D-80 2D `WidthClass × HeightClass`):
/// SwiftUI's size class each way, orientation shape, dimensions, safe insets,
/// and 2D breakpoint classification.
final class WindowReaderTests: XCTestCase {

    func testARegularSizeClassIsRegularAndAnyOtherCompact() {
        XCTAssertEqual(sizeClass(.regular), .regular)
        XCTAssertEqual(sizeClass(.compact), .compact)
        XCTAssertEqual(sizeClass(nil), .compact, "a class SwiftUI has not given yet is the phone's")
    }

    func testAWindowWiderThanTallIsOnItsSide() {
        XCTAssertEqual(windowShape(CGSize(width: 1210, height: 834)), .landscape)
        XCTAssertEqual(windowShape(CGSize(width: 834, height: 1210)), .portrait)
        XCTAssertEqual(windowShape(CGSize(width: 600, height: 600)), .portrait, "a square window is not on its side")
    }

    func testTheFactsCarryBothClassesAndTheShape() {
        let facts = windowFacts(width: .regular, height: .compact, shape: .landscape)
        XCTAssertEqual(facts, WindowFacts(width: .regular, height: .compact, shape: .landscape))
        let unknown = windowFacts(width: nil, height: nil, shape: .portrait)
        XCTAssertEqual(unknown, WindowFacts(width: .compact, height: .compact, shape: .portrait), "classes not given yet are compact")
    }

    func testBeforeTheSceneReadsTheWindowItIsAnUprightPhones() {
        XCTAssertEqual(WindowFacts.phone, WindowFacts(width: .compact, height: .regular, shape: .portrait))
    }

    func testWidthClassAndHeightClassFollowD80Breakpoints() {
        XCTAssertEqual(windowWidthClass(DishLayout.windowMedium - 1), .compact)
        XCTAssertEqual(windowWidthClass(DishLayout.windowMedium), .medium)
        XCTAssertEqual(windowWidthClass(DishLayout.windowExpanded - 1), .medium)
        XCTAssertEqual(windowWidthClass(DishLayout.windowExpanded), .expanded)
        XCTAssertEqual(windowWidthClass(DishLayout.windowLarge - 1), .expanded)
        XCTAssertEqual(windowWidthClass(DishLayout.windowLarge), .large)
        XCTAssertEqual(windowWidthClass(DishLayout.windowXlarge - 1), .large)
        XCTAssertEqual(windowWidthClass(DishLayout.windowXlarge), .xlarge)

        XCTAssertEqual(windowHeightClass(DishLayout.windowHeightCompact - 1), .compact)
        XCTAssertEqual(windowHeightClass(DishLayout.windowHeightCompact), .medium)
        XCTAssertEqual(windowHeightClass(DishLayout.windowHeightMedium - 1), .medium)
        XCTAssertEqual(windowHeightClass(DishLayout.windowHeightMedium), .expanded)
        XCTAssertEqual(windowHeightClass(700, verticalSizeClass: .compact), .compact, "compact verticalSizeClass always wins")
    }

    func testSafeInsetsContributeToTotalWindowMetricsAndPageInset() {
        let iPhoneLandscape = WindowFacts(
            width: .compact,
            height: .compact,
            shape: .landscape,
            widthPoints: 734,
            heightPoints: 372,
            safeAreaInsets: EdgeInsets(top: 0, leading: 59, bottom: 21, trailing: 59)
        )
        XCTAssertEqual(iPhoneLandscape.totalWidthPoints, 852)
        XCTAssertEqual(iPhoneLandscape.totalHeightPoints, 393)
        XCTAssertEqual(iPhoneLandscape.widthClass, .expanded)
        XCTAssertEqual(iPhoneLandscape.heightClass, .compact)
        XCTAssertTrue(iPhoneLandscape.isCompactHeight)
        XCTAssertEqual(iPhoneLandscape.pageInset, DishSpace.pageMedium)
        XCTAssertEqual(WindowFacts.phone.pageInset, DishSpace.page)
    }
}
