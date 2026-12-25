// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import DishEngine
import SwiftUI
import UIKit
import XCTest
@testable import Dish

/// The play screens (C2, C3, C4) and the touchpad: the PC pill, the way
/// out, the gamepad's labels and touchpad for each emulated pad, and the
/// words and glyphs of the mouse and the touchpad.
final class PlayMappersTests: XCTestCase {

    private func cover(
        _ play: PlayFacts? = FactsFixture.play(),
        screen: PlayScreen = .gamepad,
        session: SessionFact? = nil,
        window: WindowFacts = WindowFixture.phoneOnItsSide
    ) -> PlayCoverState {
        playCoverState(facts: FactsFixture.shell(session: session, play: play), screen: screen, window: window)
    }

    // MARK: - The pill

    func testThePillNamesThePCAndItsLatencyInTheOnlineColour() {
        let pill = cover(session: FactsFixture.streaming()).pill
        XCTAssertEqual(
            pill,
            PlayPillState(pcName: "Living Room PC", detail: "4 ms", mark: .dot(DishTheme.success), detailColor: DishTheme.success)
        )
    }

    func testAPillWithNoLatencyYetSaysStreaming() {
        XCTAssertEqual(cover(session: FactsFixture.streaming(latencyMs: nil)).pill?.detail, "Streaming")
    }

    func testAPCThatStoppedAnsweringTurnsThePillToTheError() {
        let pill = cover(session: FactsFixture.stopped).pill
        XCTAssertEqual(pill?.detail, "Stopped responding")
        XCTAssertEqual(pill?.mark, .dot(DishTheme.error))
    }

    func testWithNoSessionThereIsNoPill() {
        XCTAssertNil(cover().pill)
    }

    /// The gamepad left alone counts down like the tabs do: the pill's detail
    /// takes the last seconds, and the latency comes back once a touch lands.
    func testThePillCountsDownToLowPower() {
        let counting = LowPowerFact(countdown: 5, due: false)
        XCTAssertEqual(playPill(FactsFixture.streaming(), lowPower: counting)?.detail, "Low power in 5 s")
        XCTAssertEqual(playPill(FactsFixture.streaming(), lowPower: .idle)?.detail, "4 ms")
        XCTAssertEqual(playPill(FactsFixture.stopped, lowPower: counting)?.detail, "Stopped responding", "nothing counts there")
    }

    /// A served slot bound to a PC with no session up reads lost, so the
    /// screen never goes quiet without a word.
    func testAServedSlotWhosePCIsDownReadsLost() {
        let lost = DestinationFact(id: "lr", name: "Living Room PC", health: .lost)
        let pill = cover(FactsFixture.play(destination: lost)).pill
        XCTAssertEqual(
            pill,
            PlayPillState(pcName: "Living Room PC", detail: "Connection lost", mark: .dot(DishTheme.error), detailColor: DishTheme.error)
        )
        XCTAssertEqual(
            cover(FactsFixture.play(destination: lost), session: FactsFixture.streaming()).pill?.detail,
            "4 ms",
            "the session's word first"
        )
    }

    /// A served slot whose PC is being reached for spins, and the session
    /// coming back at the person's asking spins the same way.
    func testAPCBeingReachedForSpinsOnThePill() {
        let reaching = DestinationFact(id: "lr", name: "Living Room PC", health: .connecting)
        XCTAssertEqual(
            cover(FactsFixture.play(destination: reaching)).pill,
            PlayPillState(pcName: "Living Room PC", detail: "Connecting…", mark: .busy, detailColor: DishTheme.muted)
        )
        XCTAssertEqual(cover(session: FactsFixture.reconnecting).pill?.mark, .busy)
        let failed = SessionFact(pcName: "Living Room PC", pads: 1, latencyMs: nil, phase: .failed(.dataPathBlocked))
        XCTAssertEqual(
            cover(session: failed).pill?.detail,
            "Connection lost",
            "the pill has no room for the reason; the accessory words it"
        )
        XCTAssertEqual(cover(session: failed).pill?.mark, .dot(DishTheme.error))
        let online = DestinationFact(id: "lr", name: "Living Room PC", health: .online)
        XCTAssertEqual(cover(FactsFixture.play(destination: online)).pill?.detail, "Online", "a PC up with no session word yet")
    }

    // MARK: - The way out, the glyphs and the touchpad

    func testTheWayOutIsABackButtonOnEveryScreen() {
        for screen in PlayScreen.allCases {
            XCTAssertEqual(cover(screen: screen).back, "Back", "\(screen)")
        }
    }

    func testTheMouseAndTheTouchpadWearTheirGlyphs() {
        XCTAssertEqual(cover(screen: .mouse).mouse.symbol, "computermouse")
        XCTAssertEqual(cover(screen: .touchpad).touchpad.symbol, "rectangle.and.hand.point.up.left")
        XCTAssertEqual(playScreenSymbol(.mouse), cover().mouse.symbol, "the row's Open mouse wears the same glyph")
        XCTAssertEqual(playScreenSymbol(.touchpad), cover().touchpad.symbol)
    }

    /// A DualShock 4, a DualSense and an Edge carry a touchpad, so their
    /// gamepad draws one; an Xbox pad and a Switch Pro have none.
    func testTheGamepadCarriesTheTouchpadOfThePadItEmulates() {
        XCTAssertTrue(cover(FactsFixture.play(emulateAs: .dualSense)).trackpad)
        XCTAssertTrue(cover(FactsFixture.play(emulateAs: .dualShock4)).trackpad)
        XCTAssertTrue(cover(FactsFixture.play(emulateAs: .dualSenseEdge)).trackpad)
        XCTAssertFalse(cover(FactsFixture.play(emulateAs: .xboxWireless)).trackpad)
        XCTAssertFalse(cover(FactsFixture.play(emulateAs: .switchPro)).trackpad)
        XCTAssertFalse(cover(nil).trackpad, "no play facts yet: the default Xbox pad")
    }

    /// L3 and R3 are sticks of their own beside each stick, seven tenths of
    /// it, as Android's are.
    func testTheClickSticksAreSevenTenthsOfTheSticks() {
        XCTAssertEqual(PadMetrics.compact.clickStick, 90)
        XCTAssertEqual(PadMetrics.compact.clickStickThumb, 42)
        XCTAssertEqual(PadMetrics.regular.clickStick, 140)
        XCTAssertEqual(PadMetrics.regular.clickStickThumb, 64)
        XCTAssertEqual(PadMetrics.compact.clickStick / PadMetrics.compact.stick, 0.7, accuracy: 0.01)
        XCTAssertEqual(PadMetrics.regular.clickStick / PadMetrics.regular.stick, 0.7, accuracy: 0.01)
    }

    func testTheTouchpadIsTwiceAsWideAsItIsHighAtEitherMeasure() {
        XCTAssertEqual(PadMetrics.compact.trackpad, CGSize(width: 200, height: 100))
        XCTAssertEqual(PadMetrics.regular.trackpad, CGSize(width: 300, height: 150))
    }

    // MARK: - The gamepad

    func testAnXboxPadDrawsItsLettersInItsColours() {
        let pad = cover(FactsFixture.play(emulateAs: .xboxWireless)).gamepad
        XCTAssertEqual([pad.leftShoulder, pad.rightShoulder, pad.leftTrigger, pad.rightTrigger], ["LB", "RB", "LT", "RT"])
        XCTAssertEqual(pad.bottom, FaceButtonState(button: .faceA, glyph: .letter("A"), tint: DishTheme.padGreen))
        XCTAssertEqual(pad.right.tint, DishTheme.padRed)
        XCTAssertEqual(pad.left.tint, DishTheme.padBlue)
        XCTAssertEqual(pad.top.glyph, .letter("Y"))
        XCTAssertEqual([pad.leftThumb, pad.rightThumb], ["L3", "R3"])
    }

    func testAPlayStationPadDrawsItsGlyphs() {
        for emulated in [EmulatedPad.dualSense, .dualShock4, .dualSenseEdge] {
            let pad = cover(FactsFixture.play(emulateAs: emulated)).gamepad
            XCTAssertEqual([pad.leftShoulder, pad.leftTrigger], ["L1", "L2"])
            XCTAssertEqual(pad.bottom.glyph, .symbol("xmark"))
            XCTAssertEqual(pad.top.glyph, .symbol("triangle"))
            XCTAssertEqual(pad.left.tint, DishTheme.padPink)
        }
    }

    func testASwitchProNamesItsButtonsWhereNintendoPutsThem() {
        let pad = cover(FactsFixture.play(emulateAs: .switchPro)).gamepad
        XCTAssertEqual([pad.leftTrigger, pad.rightTrigger], ["ZL", "ZR"])
        XCTAssertEqual(pad.bottom, FaceButtonState(button: .faceA, glyph: .letter("B"), tint: DishTheme.onSurface))
        XCTAssertEqual(pad.right.glyph, .letter("A"))
    }

    func testWithNoPlayFactsYetTheGamepadIsAnXboxPad() {
        XCTAssertEqual(cover(nil).gamepad.leftShoulder, "LB")
    }

    // MARK: - The mouse and the touchpad

    func testTheMouseWordsItsButtonsAndItsHint() {
        let mouse = cover(screen: .mouse).mouse
        XCTAssertEqual(
            mouse,
            MouseCoverState(
                symbol: "computermouse",
                eyebrow: "Mouse",
                left: "Left",
                scroll: "Scroll",
                right: "Right",
                hint: "Drag to move the pointer",
                pointerRefusedTitle: nil,
                pointerRefusedDetail: nil
            )
        )
    }

    func testTheMouseShowsUipiBannerWhenPointerRefused() {
        let refused = PlayFacts(
            screen: .mouse,
            emulateAs: .xboxWireless,
            rumble: true,
            motion: false,
            motionAvailability: .padHasNone,
            pointerRefused: true
        )
        let mouse = cover(refused, screen: .mouse).mouse
        XCTAssertEqual(mouse.pointerRefusedTitle, "Pointer paused by Windows")
        XCTAssertNotNil(mouse.pointerRefusedDetail)
    }

    func testIPadMini744PtPortraitScalesCompactMetricsToPreventOverflow() {
        let miniPortrait = WindowFacts(width: .regular, height: .regular, shape: .portrait, widthPoints: 744, heightPoints: 1133)
        let layout = padLayout(miniPortrait, features: .dualSense)
        XCTAssertEqual(layout.mode, .upright)
        XCTAssertLessThan(layout.metrics.stick, PadMetrics.compact.stick)
        XCTAssertEqual(layout.band, DishSize.padUprightHeight)
        XCTAssertLessThanOrEqual(layout.requiredSize.width, miniPortrait.widthPoints)
        XCTAssertLessThanOrEqual(layout.requiredSize.height, DishSize.padUprightHeight)
    }

    func testTheTouchpadWordsItsClickZonesAndItsHint() {
        let touchpad = cover(screen: .touchpad).touchpad
        XCTAssertEqual(
            touchpad,
            TouchpadCoverState(
                symbol: "rectangle.and.hand.point.up.left",
                eyebrow: "Touchpad",
                click: "Click",
                hint: "Use one or two fingers"
            )
        )
    }

    func testTheCoverCarriesTheScreenItShows() {
        for screen in PlayScreen.allCases {
            XCTAssertEqual(cover(screen: screen).screen, screen)
        }
    }

    // MARK: - The room the window gives

    func testAPhoneOnItsSideKeepsThePhonesGamepad() {
        let layout = cover(window: WindowFixture.phoneOnItsSide).pad
        XCTAssertEqual(layout.mode, .landscape)
        XCTAssertEqual(layout.metrics, .compact)
        XCTAssertNil(layout.band)
        let phone = PadMetrics(
            stick: DishSize.padStick,
            stickThumb: DishSize.padStickThumb,
            clickStick: DishSize.padClickStick,
            clickStickThumb: DishSize.padClickStickThumb,
            face: DishSize.padFace,
            dpadKey: DishSize.padDpadKey,
            rail: DishSize.padRail,
            trackpad: CGSize(width: DishSize.padTrackpadWidth, height: DishSize.padTrackpadHeight)
        )
        XCTAssertEqual(PadMetrics.compact, phone)
    }

    func testAnIPadOnItsSideGrowsTheSticksFacesRailsAndDpad() {
        let layout = cover(window: WindowFixture.iPadOnItsSide).pad
        XCTAssertEqual(layout.mode, .landscape)
        XCTAssertEqual(layout.metrics, .regular)
        XCTAssertNil(layout.band)
        XCTAssertGreaterThan(PadMetrics.regular.stick, DishSize.padStick)
        XCTAssertGreaterThan(PadMetrics.regular.face, DishSize.padFace)
        XCTAssertGreaterThan(PadMetrics.regular.dpadKey, DishSize.padDpadKey)
        XCTAssertGreaterThan(PadMetrics.regular.rail, DishSize.padRail)
    }

    func testAProMaxOnItsSideIsRegularAcrossButShortAndKeepsThePhonesGamepad() {
        let layout = cover(window: WindowFixture.proMaxOnItsSide).pad
        XCTAssertEqual(layout.mode, .landscape)
        XCTAssertEqual(layout.metrics, .compact)
        XCTAssertNil(layout.band)
    }

    /// Tall upright tablets place the upright gamepad in a bottom band along
    /// where the hands hold the device.
    func testAnUprightIPadStandsTheGamepadAlongTheBottom() {
        let layout = cover(window: WindowFixture.iPadUpright).pad
        XCTAssertEqual(layout.mode, .upright)
        XCTAssertEqual(layout.band, DishSize.padUprightHeight)
        XCTAssertLessThanOrEqual(layout.requiredSize.width, WindowFixture.iPadUpright.widthPoints)
        XCTAssertLessThanOrEqual(layout.requiredSize.height, DishSize.padUprightHeight)
    }

    func testIPadMini744ptScalesDownCompactMetricsToAvoidOverflow() {
        let iPadMiniPortrait = WindowFacts(width: .regular, height: .regular, shape: .portrait, widthPoints: 744, heightPoints: 1133)
        let dualSense = FactsFixture.play(emulateAs: .dualSense)
        let layout = cover(dualSense, window: iPadMiniPortrait).pad
        XCTAssertEqual(layout.mode, .upright)
        XCTAssertEqual(layout.band, DishSize.padUprightHeight)
        XCTAssertLessThan(layout.metrics.stick, PadMetrics.compact.stick)
        XCTAssertGreaterThan(layout.metrics.stick, 0)

        let narrowSplit = WindowFacts(width: .regular, height: .regular, shape: .landscape, widthPoints: 744, heightPoints: 700)
        let splitLayout = cover(dualSense, window: narrowSplit).pad
        XCTAssertEqual(splitLayout.mode, .landscape)
        XCTAssertNil(splitLayout.band)
        XCTAssertLessThanOrEqual(splitLayout.requiredSize.width, 744)
        XCTAssertLessThanOrEqual(splitLayout.requiredSize.height, 700)
    }

    func testMouseSurfaceLayoutStacksInPortraitAndNarrowSplitAndScalesProportionallyInLandscape() {
        if case .stacked = mouseSurfaceLayout(for: CGSize(width: 320, height: 568)) {
            // expected
        } else {
            XCTFail("320 pt split view must stack MouseCover")
        }
        if case .stacked = mouseSurfaceLayout(for: CGSize(width: 393, height: 852)) {
            // expected
        } else {
            XCTFail("portrait phone must stack MouseCover")
        }
        if case .stacked = mouseSurfaceLayout(for: CGSize(width: 470, height: 390)) {
            // expected
        } else {
            XCTFail("width < 480 must stack MouseCover")
        }
        XCTAssertEqual(mouseSurfaceLayout(for: CGSize(width: 667, height: 375)), .sideBySide(columnWidth: 180))
        XCTAssertEqual(mouseSurfaceLayout(for: CGSize(width: 500, height: 375)), .sideBySide(columnWidth: 170))
    }

    func testPlayCoverSelectsTargetSessionAndDistinctClickStickLabelsAndMirroredOffsets() {
        let pcA = SessionFact(id: "pc-a", pcName: "Office PC", pads: 1, latencyMs: 8, phase: .streaming)
        let pcB = SessionFact(id: "pc-b", pcName: "Living Room PC", pads: 1, latencyMs: 3, phase: .streaming)
        let play = PlayFacts(
            screen: .gamepad,
            emulateAs: .dualSense,
            rumble: true,
            motion: false,
            motionAvailability: .padHasNone,
            targetConnectionId: "pc-b"
        )
        let state = playCoverState(play: play, sessions: [pcA, pcB], screen: .gamepad, window: WindowFixture.phoneOnItsSide)
        XCTAssertEqual(state.pill?.pcName, "Living Room PC")
        XCTAssertEqual(state.pill?.detail, "3 ms")
        XCTAssertEqual(state.arrange.title(for: .leftClickStick), "L3 stick")
        XCTAssertEqual(state.arrange.title(for: .rightClickStick), "R3 stick")
        XCTAssertNotEqual(state.arrange.title(for: .leftStick), state.arrange.title(for: .leftClickStick))

        let shifted = PadClusterLayout(offsetX: 24, offsetY: -10, scale: 1.0, visible: true)
        XCTAssertEqual(clusterOffset(shifted, mirrorX: false), CGSize(width: 24, height: -10))
        XCTAssertEqual(clusterOffset(shifted, mirrorX: true), CGSize(width: -24, height: -10))

        // Linear baseline + delta drag without quadratic runaway across repeated frames.
        let frame1 = arrangedDragOffset(baselineX: 10, baselineY: -5, deltaX: 20, deltaY: 15)
        let frame2 = arrangedDragOffset(baselineX: 10, baselineY: -5, deltaX: 20, deltaY: 15)
        XCTAssertEqual(frame1.x, 30)
        XCTAssertEqual(frame1.y, 10)
        XCTAssertEqual(frame2.x, 30, "holding at the same delta must not compound")
        let clamped = arrangedDragOffset(baselineX: 100, baselineY: -100, deltaX: 80, deltaY: -80)
        XCTAssertEqual(clamped.x, PadClusterLayout.maxOffset)
        XCTAssertEqual(clamped.y, -PadClusterLayout.maxOffset)
    }

    func testTheTouchpadsClickZonesAreHalfAStick() {
        XCTAssertEqual(PadMetrics.compact.clickZone, DishSize.padStick / 2)
        XCTAssertEqual(PadMetrics.regular.clickZone, DishSize.padStickRegular / 2)
    }
}

final class PlayPictureMappersTests: XCTestCase {
    func testPictureGroundPillMenuAndNoDimOrLinkLostGuardOverLivePicture() {
        let screenPlay = ScreenPlayFacts(
            activePicturePcId: "den",
            activePicturePcName: "Den PC",
            pictureStats: ScreenStreamStats(width: 1920, height: 1080, fps: 60, latencyMs: 14, hasPicture: true),
            picturePillHidden: false,
            pictureAppId: "steam",
            pictureAppName: "Steam Big Picture",
            pictureAppIsDesktop: false,
            pictureSoundHere: true,
            pictureSoundSupported: true,
            pictureStatus: .closing,
            displayMaxFps: 120
        )
        let state = playCoverState(
            play: nil,
            session: nil,
            screenPlay: screenPlay,
            screen: .picture,
            window: WindowFixture.phoneOnItsSide
        )
        XCTAssertEqual(state.ground, DishTheme.pictureGround)
        XCTAssertEqual(state.backHint, "The picture stops here. The app keeps running.")
        XCTAssertEqual(state.pill?.pcName, "Den PC")
        XCTAssertEqual(state.pill?.detail, "Closing…")
        XCTAssertEqual(state.picture?.maxFps, 120)
        XCTAssertEqual(state.picture?.menu.controls.map(\.title), ["No controls", "Gamepad", "Touchpad", "Mouse"])
        XCTAssertEqual(state.picture?.menu.pictureStatsTitle, "Picture: 1920 × 1080 · 60 fps · 14 ms")
        XCTAssertEqual(state.picture?.menu.closeAppConfirm?.title, "Close Steam Big Picture?")
        XCTAssertNil(state.linkLostGuard)

        // Idle timer holds awake for moving picture regardless of Keep screen on, never for sound alone
        let noKeep = PreferencesFacts(deviceName: "iPhone", keepScreenOn: false, dimAfter: .never, appearance: .system)
        XCTAssertTrue(idleTimerDisabled(sessions: [], preferences: noKeep, pictureHoldingAwake: true))
        XCTAssertFalse(idleTimerDisabled(sessions: [], preferences: noKeep, pictureHoldingAwake: false))
        XCTAssertEqual(L10n.app.framesPerSecond(120), "120 fps")
    }

    @MainActor
    func testPictureMetalUIViewRespectsIsActiveAndClearsStaleBufferOnDeactivate() throws {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            64,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            nil,
            &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(buffer)
        var pending: CVPixelBuffer? = pixelBuffer

        let view = PictureMetalUIView(
            takeLatestFrame: {
                defer { pending = nil }
                return pending
            },
            maxFps: 60,
            active: false
        )
        view.attachedToWindowOverrideForTesting = true
        view.didMoveToWindow()
        XCTAssertFalse(view.isDisplayLinkRunning, "attaching while inactive must not start CADisplayLink")

        view.updateDisplayRate(maxFps: 120, active: true)
        XCTAssertTrue(view.isDisplayLinkRunning)
        view.pollFrameForTesting()
        XCTAssertTrue(view.hasRetainedFrame)

        view.updateDisplayRate(maxFps: 120, active: false)
        XCTAssertFalse(view.isDisplayLinkRunning)
        XCTAssertFalse(view.hasRetainedFrame, "deactivating must clear stale lastBuffer")

        pending = pixelBuffer
        view.updateDisplayRate(maxFps: 120, active: true)
        view.pollFrameForTesting()
        XCTAssertTrue(view.hasRetainedFrame)
        view.attachedToWindowOverrideForTesting = false
        view.didMoveToWindow()
        XCTAssertFalse(view.isDisplayLinkRunning)
        XCTAssertFalse(view.hasRetainedFrame, "detaching from window must clear stale lastBuffer")
    }
}

/// A control's touch becomes the reducer's event.
final class PlayEventMappersTests: XCTestCase {

    func testAHeldButtonPressesAndALiftReleases() {
        XCTAssertEqual(padHold(.faceA, held: true), .press(.faceA))
        XCTAssertEqual(padHold(.leftThumb, held: false), .release(.leftThumb))
    }

    func testAStickReportsItsOffsetAndItsLift() {
        XCTAssertEqual(stickMove(.left, CGVector(dx: 0.5, dy: -1)), .stick(.left, x: 0.5, y: -1))
        XCTAssertEqual(stickMove(.right, nil), .stickReleased(.right))
    }

    func testARailReportsHowFarDownAndItsLift() {
        XCTAssertEqual(railPull(.right, 0.25), .trigger(.right, railY: 0.25))
        XCTAssertEqual(railPull(.left, nil), .triggerReleased(.left))
    }

    func testTheDpadReportsItsOffsetAndItsLift() {
        XCTAssertEqual(dpadMove(CGVector(dx: 1, dy: 0)), .dpad(x: 1, y: 0))
        XCTAssertEqual(dpadMove(nil), .dpadReleased)
    }

    /// One finger on L3 or R3 presses the button and tilts the stick, as a
    /// press on a real stick does both; its lift lets go of both.
    func testAClickStickPressesItsButtonAsItTilts() {
        XCTAssertEqual(clickStickEvents(.left, CGVector(dx: 0.5, dy: -1)), [.press(.leftThumb), .stick(.left, x: 0.5, y: -1)])
        XCTAssertEqual(clickStickEvents(.right, CGVector(dx: 0, dy: 0)), [.press(.rightThumb), .stick(.right, x: 0, y: 0)])
        XCTAssertEqual(clickStickEvents(.left, nil), [.stickReleased(.left), .release(.leftThumb)])
        XCTAssertEqual(clickStickEvents(.right, nil), [.stickReleased(.right), .release(.rightThumb)])
        XCTAssertEqual(thumbButton(.left), .leftThumb)
        XCTAssertEqual(thumbButton(.right), .rightThumb)
    }

    func testAFingerKeepsItsSlotAndLifts() {
        XCTAssertEqual(fingerMove(0, CGPoint(x: -1, y: 0.5)), .finger(.first, x: -1, y: 0.5))
        XCTAssertEqual(fingerMove(1, CGPoint(x: 0, y: 0)), .finger(.second, x: 0, y: 0))
        XCTAssertEqual(fingerMove(1, nil), .lifted(.second))
    }

    func testTheDpadLightsDiagonalsWhereTheReducerReadsThem() {
        XCTAssertEqual(Float(DishSize.dpadDiagonal), dpadDiagonalThreshold)
    }
}
