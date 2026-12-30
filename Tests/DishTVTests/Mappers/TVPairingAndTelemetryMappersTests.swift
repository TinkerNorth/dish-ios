// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import Foundation
import XCTest

/// The words of a stream's one-tap fix and the pairing countdown on Apple TV.
final class TVPairingAndTelemetryMappersTests: XCTestCase {

    private let words = L10n.app

    func testEveryDiagnosticFixHasItsMessageAndTheActionThatFixesIt() {
        let posix = Locale(identifier: "en_US_POSIX")
        let blocked = tvDiagnosticFixCopy(.udpPortBlocked(port: 47998), locale: posix, words: words)
        XCTAssertEqual(blocked.message, words.diagnosticUdpBlocked(47998))
        XCTAssertEqual(blocked.actionTitle, words.tryAgain)

        let headless = tvDiagnosticFixCopy(.headlessDisplayOff, locale: posix, words: words)
        XCTAssertEqual(headless.message, words.diagnosticDisplayOff)
        XCTAssertEqual(headless.actionTitle, words.enableVirtualDisplayAction)

        let lossy = tvDiagnosticFixCopy(.sustainedPacketLoss(lossPercent: 7.26), locale: posix, words: words)
        XCTAssertEqual(lossy.message, words.diagnosticHighLoss("7.3"), "the loss is shown to one decimal")
        XCTAssertEqual(lossy.actionTitle, words.lowerBitrateAction)

        let decoder = tvDiagnosticFixCopy(.decoderFallbackToH264(failedCodec: "HEVC"), locale: posix, words: words)
        XCTAssertEqual(decoder.message, words.diagnosticDecoderFailed("HEVC"))
        XCTAssertEqual(decoder.actionTitle, words.switchToH264Action)
    }

    func testTheLossIsWrittenInThePersonsNumberFormat() {
        let german = tvDiagnosticFixCopy(.sustainedPacketLoss(lossPercent: 12.5), locale: Locale(identifier: "de_DE"), words: words)
        XCTAssertEqual(german.message, words.diagnosticHighLoss("12,5"))
    }

    func testTheCountdownRoundsUpToTheSecondAndNeverGoesBelowZero() {
        XCTAssertEqual(tvRemainingCountdown(0), "0:00")
        XCTAssertEqual(tvRemainingCountdown(-500), "0:00")
        XCTAssertEqual(tvRemainingCountdown(1), "0:01", "a started second counts")
        XCTAssertEqual(tvRemainingCountdown(1000), "0:01")
        XCTAssertEqual(tvRemainingCountdown(59001), "1:00")
        XCTAssertEqual(tvRemainingCountdown(65000), "1:05")
        XCTAssertEqual(tvRemainingCountdown(600_000), "10:00")
    }
}
