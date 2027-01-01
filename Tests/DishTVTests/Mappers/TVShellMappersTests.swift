// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import XCTest

/// What the Apple TV shell decides and says: who owns focus while a stream
/// plays, and the words of controllers a PC bound, of a multi-stream refusal
/// and of sound that ended.
final class TVShellMappersTests: XCTestCase {

    private let words = L10n.app

    func testTheShellOwnsFocusUnlessAStreamPlaysWithNoModalUp() {
        XCTAssertTrue(tvShellOwnsFocus(isStreaming: false, hasActiveModal: false))
        XCTAssertTrue(tvShellOwnsFocus(isStreaming: false, hasActiveModal: true))
        XCTAssertFalse(tvShellOwnsFocus(isStreaming: true, hasActiveModal: false))
        XCTAssertTrue(tvShellOwnsFocus(isStreaming: true, hasActiveModal: true))
    }

    func testAStreamStandsInFrontOfTheTabsAndKeepsAToastWaiting() {
        let toast = TVToastMessage(message: "Bound")
        let tabs = tvShellLayers(isStreaming: false, toast: toast)
        XCTAssertEqual(tabs.tabsOpacity, 1)
        XCTAssertTrue(tabs.tabsEnabled)
        XCTAssertFalse(tabs.showsPlayCover)
        XCTAssertEqual(tabs.toast?.message, "Bound")
        XCTAssertNil(tvShellLayers(isStreaming: false, toast: nil).toast)

        let stream = tvShellLayers(isStreaming: true, toast: toast)
        XCTAssertEqual(stream.tabsOpacity, 0)
        XCTAssertFalse(stream.tabsEnabled)
        XCTAssertTrue(stream.showsPlayCover)
        XCTAssertNil(stream.toast)
    }

    func testOneControllerBoundByItsPCIsNamedAndSeveralAreCounted() {
        XCTAssertEqual(
            tvControllersAutoBoundMessage(names: ["DualSense"], pcName: "Den PC", words: words),
            words.controllerBoundToPC("DualSense", "Den PC")
        )
        XCTAssertEqual(
            tvControllersAutoBoundMessage(names: ["DualSense", "Xbox"], pcName: "Den PC", words: words),
            words.controllersBoundToPC(2, "Den PC")
        )
        XCTAssertEqual(tvControllersAutoBoundMessage(names: [], pcName: "Den PC", words: words), words.controllersBoundToPC(0, "Den PC"))
    }

    func testEveryLimitCodeSaysTheLimitWasReached() {
        for code in [
            ProtocolConstants.v8ErrorVirtualDisplayLimitReached,
            ProtocolConstants.v8ErrorStreamLimitReached,
            ProtocolConstants.v8ErrorCastLimitReached
        ] {
            XCTAssertEqual(tvMultiStreamErrorMessage(code: code, words: words), words.virtualDisplayLimitReached, code)
        }
    }

    func testTheDriverCodesNameWhatIsWrongWithTheDriver() {
        XCTAssertEqual(
            tvMultiStreamErrorMessage(code: ProtocolConstants.v8ErrorVirtualDisplayDriverOutdated, words: words),
            words.startNewScreenDriverOutdated
        )
        XCTAssertEqual(
            tvMultiStreamErrorMessage(code: ProtocolConstants.v8ErrorVirtualDisplayDriverUnavailable, words: words),
            words.startNewScreenDriverMissing
        )
    }

    func testACodeIsReadWhateverItsCaseAndAnUnknownOneFallsBackToTheGeneralWord() {
        XCTAssertEqual(
            tvMultiStreamErrorMessage(code: ProtocolConstants.v8ErrorStreamLimitReached.lowercased(), words: words),
            words.virtualDisplayLimitReached
        )
        XCTAssertEqual(tvMultiStreamErrorMessage(code: "SOMETHING_NEW", words: words), words.couldntShowTheScreen)
        XCTAssertEqual(tvMultiStreamErrorMessage(code: "", words: words), words.couldntShowTheScreen)
    }

    func testSoundStoppedOnThePCNamesThePC() {
        XCTAssertEqual(tvSoundEndedMessage(pcName: "Den PC", reason: .adminStopped, words: words), words.stoppedOnPcMessage("Den PC"))
    }

    func testEveryOtherReasonSoundEndsForHasItsOwnWords() {
        let expected: [ScreenEndReason: String] = [
            .takenOver: words.anotherDeviceTookTheSound,
            .captureFailed: words.couldntPlayTheSound,
            .encoderFailed: words.couldntPlayTheSound,
            .viewerFailed: words.couldntPlayTheSound,
            .viewerLost: words.soundConnectionLost,
            .sessionClosed: words.soundConnectionLost,
            .appExited: words.soundStopped,
            .launchFailed: words.soundStopped,
            .closed: words.soundStopped,
            .stopped: words.soundStopped,
            .disabledByHost: words.soundStopped,
            .shutdown: words.soundStopped,
            .restarted: words.soundStopped
        ]
        XCTAssertEqual(Set(expected.keys).union([.adminStopped]), Set(ScreenEndReason.allCases), "every reason is worded")
        for (reason, message) in expected {
            XCTAssertEqual(tvSoundEndedMessage(pcName: "Den PC", reason: reason, words: words), message, "\(reason)")
        }
    }
}
