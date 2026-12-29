// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Verifies `InputOwnershipReducer` (`D-113`, `LH-XPLAT-10`, `LH-XPLAT-11`) and
/// zero-leak Play chord / Desktop virtual mouse logic (`PlayGamepadChordLogic`).
final class InputOwnershipAndChordTests: XCTestCase {

    func testTvOsInputOwnershipEnforcesStrictMutualExclusionInvariant() {
        for isPlay in [false, true] {
            for isActive in [false, true] {
                for mode in [SessionInputMode.game, .desktop] {
                    for overlay in [false, true] {
                        for modal in [false, true] {
                            let plan = resolveInputOwnership(InputOwnershipFacts(
                                platform: .tvOS,
                                isPlaySurfaceActive: isPlay,
                                isSceneActive: isActive,
                                sessionMode: mode,
                                overlayBlockingInput: overlay,
                                shellHasModalOrFocus: modal,
                                hasPhysicalController: true
                            ))
                            XCTAssertEqual(
                                plan.tvControllerUserInteractionEnabled,
                                plan.padFeedMode == .suppressedForUi,
                                "tvOS UI interaction and PadFeed forwarding must be strictly mutually exclusive"
                            )
                            XCTAssertEqual(plan.resolvedTouchControlMode, .none)
                        }
                    }
                }
            }
        }
    }

    func testMobileDesktopModePreservesTouchPointerWhenPhysicalControllerAttached() {
        let iPadDesktop = resolveInputOwnership(InputOwnershipFacts(
            platform: .iPad,
            isPlaySurfaceActive: true,
            isSceneActive: true,
            sessionMode: .desktop,
            hasPhysicalController: true
        ))
        XCTAssertEqual(iPadDesktop.resolvedTouchControlMode, .directTouch)
        XCTAssertFalse(iPadDesktop.tvControllerUserInteractionEnabled)

        let iPhoneDesktop = resolveInputOwnership(InputOwnershipFacts(
            platform: .iPhone,
            isPlaySurfaceActive: true,
            isSceneActive: true,
            sessionMode: .desktop,
            hasPhysicalController: true
        ))
        XCTAssertEqual(iPhoneDesktop.resolvedTouchControlMode, .trackpad)
        XCTAssertFalse(iPhoneDesktop.tvControllerUserInteractionEnabled)

        let iPhoneGameWithPad = resolveInputOwnership(InputOwnershipFacts(
            platform: .iPhone,
            isPlaySurfaceActive: true,
            isSceneActive: true,
            sessionMode: .game,
            hasPhysicalController: true
        ))
        XCTAssertEqual(iPhoneGameWithPad.resolvedTouchControlMode, .none)
    }

    func testHoldStartSuppressorStripsStartBitAndDistinguishesTapVs800msHold() {
        var suppressor = HoldStartSuppressor()
        let startDown = GamepadReport(buttons: WireButton.start.bit | WireButton.faceA.bit)

        // Short press (< 800 ms) strips Start while held and emits synthetic tap on release.
        let r1 = suppressor.filter(report: startDown, nowNs: 1_000_000_000)
        XCTAssertEqual(r1.wireReport.buttons, WireButton.faceA.bit)
        XCTAssertFalse(r1.emitSyntheticTap)
        XCTAssertFalse(r1.modeToggled)

        let r2 = suppressor.filter(report: .released, nowNs: 1_200_000_000)
        XCTAssertTrue(r2.emitSyntheticTap)
        XCTAssertFalse(r2.modeToggled)

        // Long hold (>= 800 ms) triggers modeToggled once and never emits tap on release.
        _ = suppressor.filter(report: startDown, nowNs: 2_000_000_000)
        XCTAssertFalse(suppressor.pollHoldExpiry(nowNs: 2_799_000_000))
        XCTAssertTrue(suppressor.pollHoldExpiry(nowNs: 2_800_000_000))
        XCTAssertFalse(suppressor.pollHoldExpiry(nowNs: 3_000_000_000), "Hold fires only once")

        let releaseAfterHold = suppressor.filter(report: .released, nowNs: 3_100_000_000)
        XCTAssertFalse(releaseAfterHold.emitSyntheticTap)
    }

    func testOverlayChordDetectorStripsAllFourButtonsUntilReleased() {
        var detector = OverlayChordDetector()
        let chord = GamepadReport(buttons: OverlayChordDetector.chordMask | WireButton.faceB.bit)
        let first = detector.filter(report: chord)
        XCTAssertTrue(first.triggered)
        XCTAssertEqual(first.wireReport.buttons, WireButton.faceB.bit)

        let partialRelease = GamepadReport(buttons: WireButton.leftShoulder.bit | WireButton.faceB.bit)
        let second = detector.filter(report: partialRelease)
        XCTAssertFalse(second.triggered)
        XCTAssertEqual(second.wireReport.buttons, WireButton.faceB.bit, "Must suppress remaining chord bits until full release")

        let clean = detector.filter(report: .released)
        XCTAssertFalse(clean.triggered)
        let afterClean = detector.filter(report: GamepadReport(buttons: WireButton.leftShoulder.bit))
        XCTAssertEqual(afterClean.wireReport.buttons, WireButton.leftShoulder.bit)
    }

    func testDesktopVirtualMouseMapperMapsSticksButtonsArrowsAndYKeyboardEdge() {
        var mapper = DesktopVirtualMouseMapper()
        let report = GamepadReport(
            buttons: WireButton.faceA.bit | WireButton.faceB.bit | WireButton.faceX.bit
                | WireButton.faceY.bit | WireButton.leftShoulder.bit | WireButton.rightShoulder.bit | 0x0001,
            lx: 20000,
            ly: 20000,
            rx: 24000,
            ry: 24000
        )
        let frame1 = mapper.map(report: report)
        XCTAssertGreaterThan(frame1.dx, 0)
        XCTAssertLessThan(frame1.dy, 0)
        XCTAssertGreaterThan(frame1.scrollH, 0)
        XCTAssertGreaterThan(frame1.scrollV, 0)
        XCTAssertEqual(
            frame1.buttons,
            ProtocolConstants.pointerButtonLeft | ProtocolConstants.pointerButtonRight
                | ProtocolConstants.pointerButtonMiddle | ProtocolConstants.pointerButtonX1
                | ProtocolConstants.pointerButtonX2
        )
        XCTAssertEqual(frame1.dpadMask, 0x01)
        XCTAssertTrue(frame1.toggleVirtualKeyboard)

        let frame2 = mapper.map(report: report)
        XCTAssertFalse(frame2.toggleVirtualKeyboard, "Y toggle must be edge-triggered")
    }
}
