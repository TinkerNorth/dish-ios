// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import XCTest

/// What the Apple TV Play surface draws and asks, from the two narrow Play
/// slices: the confirmations its commands open.
final class TVPlayCoverMappersTests: XCTestCase {

    // MARK: - Close app and Force close

    func testCloseAppNamesTheAppAsThePictureDoesAndByItsIdWhenThePictureHasNoName() {
        XCTAssertEqual(
            tvCloseAppConfirmation(appId: "hades", picture: ActivePictureFacts(appId: "hades", appName: "Hades")),
            .closeApp(appId: "hades", appName: "Hades")
        )
        XCTAssertEqual(
            tvCloseAppConfirmation(appId: "hades", picture: ActivePictureFacts()),
            .closeApp(appId: "hades", appName: "hades")
        )
    }

    func testForceCloseNamesTheStillRunningAppFirstThenThePicturesThenTheId() {
        let named = ActivePictureFacts(appId: "hades", appName: "Hades")
        XCTAssertEqual(
            tvForceCloseAppConfirmation(appId: "celeste", picture: named, overlay: PlayOverlayFacts(stillRunningAppName: "Celeste")),
            .forceCloseApp(appId: "celeste", appName: "Celeste")
        )
        XCTAssertEqual(
            tvForceCloseAppConfirmation(appId: "hades", picture: named, overlay: PlayOverlayFacts()),
            .forceCloseApp(appId: "hades", appName: "Hades")
        )
        XCTAssertEqual(
            tvForceCloseAppConfirmation(appId: "hades", picture: ActivePictureFacts(), overlay: PlayOverlayFacts()),
            .forceCloseApp(appId: "hades", appName: "hades")
        )
    }
}
