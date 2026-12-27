// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import DishEngine
import DishSharedUI
import SwiftUI
import XCTest
@testable import Dish

/// D-96 video-player Play surface, translucent Command Overlay, transient status
/// banner, 2 Hz opt-in Telemetry HUD, and Metal picture view lifecycle tests.
final class PlayPictureMappersTests: XCTestCase {

    func testPictureGroundOverlayAndNoLinkLostGuardOverLivePicture() {
        let screenPlay = ScreenPlayFacts(
            activePicturePcId: "den",
            activePicturePcName: "Den PC",
            pictureStats: ScreenStreamStats(width: 1920, height: 1080, fps: 60, latencyMs: 14, hasPicture: true),
            pictureOverlayVisible: true,
            pictureTelemetryHudEnabled: true,
            pictureAppId: "steam",
            pictureAppName: "Steam Big Picture",
            pictureAppIsDesktop: false,
            pictureSoundHere: true,
            pictureSoundSupported: true,
            pictureAudioState: .soundOn,
            pictureStatus: .closing,
            displayMaxFps: 120
        )
        let state = playCoverState(play: nil, session: nil, screenPlay: screenPlay, screen: .picture, window: WindowFixture.phoneOnItsSide)
        XCTAssertEqual(state.ground, DishTheme.pictureGround)
        XCTAssertEqual(state.backHint, "The picture stops here. The app keeps running.")
        XCTAssertEqual(state.pill?.pcName, "Den PC")
        XCTAssertEqual(state.pill?.detail, "Closing…")
        XCTAssertEqual(state.picture?.maxFps, 120)
        XCTAssertEqual(state.picture?.overlayVisible, true)
        XCTAssertEqual(state.picture?.telemetryHudEnabled, true)
        XCTAssertEqual(state.picture?.telemetryCondensed, false)
        XCTAssertEqual(state.picture?.banner?.text, "Closing…")
        XCTAssertEqual(state.picture?.overlay.title, "Steam Big Picture · Den PC")
        XCTAssertEqual(state.picture?.overlay.resumeTitle, "Resume")
        XCTAssertEqual(state.picture?.overlay.leaveStreamTitle, "Leave stream")
        XCTAssertEqual(
            state.picture?.overlay.leaveStreamHint,
            "Stops viewing here. The app keeps running on the PC so you can resume later."
        )
        XCTAssertEqual(state.picture?.overlay.controls.map(\.title), ["No controls", "Gamepad", "Touchpad", "Mouse"])
        XCTAssertEqual(state.picture?.overlay.closeAppConfirm?.title, "Close Steam Big Picture?")
        XCTAssertEqual(state.picture?.overlay.telemetryTitle, "Telemetry")
        XCTAssertEqual(state.picture?.overlay.soundTitle, "Mute")
        XCTAssertNil(state.linkLostGuard)
    }

    func testIdleTimerHoldsAwakeForMovingPictureOnly() {
        let noKeep = PreferencesFacts(deviceName: "iPhone", keepScreenOn: false, dimAfter: .never, appearance: .system)
        XCTAssertTrue(idleTimerDisabled(sessions: [], preferences: noKeep, pictureHoldingAwake: true))
        XCTAssertFalse(idleTimerDisabled(sessions: [], preferences: noKeep, pictureHoldingAwake: false))
        XCTAssertEqual(L10n.app.framesPerSecond(120), "120 fps")
    }

    func testZeroChromeAtRestDesktopHidesCloseAndStillRunningOffersForceClose() {
        let desktopAtRest = ScreenPlayFacts(
            activePicturePcId: "den",
            activePicturePcName: "Den PC",
            pictureOverlayVisible: false,
            pictureAppId: "desktop",
            pictureAppName: "Desktop",
            pictureAppIsDesktop: true,
            pictureSoundHere: false,
            pictureSoundSupported: true
        )
        let desktopState = playCoverState(
            play: nil,
            session: nil,
            screenPlay: desktopAtRest,
            screen: .gamepad,
            window: WindowFacts.phone
        )
        XCTAssertEqual(desktopState.picture?.overlayVisible, false)
        XCTAssertEqual(desktopState.picture?.showsSummonHandle, true)
        XCTAssertEqual(desktopState.picture?.telemetryCondensed, true)
        XCTAssertNil(desktopState.picture?.banner)
        XCTAssertNil(desktopState.picture?.overlay.closeAppConfirm)
        XCTAssertEqual(desktopState.picture?.overlay.soundTitle, "Unmute")
        XCTAssertEqual(desktopState.picture?.overlay.arrangeTitle, "Arrange")

        let stillRunning = ScreenPlayFacts(
            activePicturePcId: "den",
            activePicturePcName: "Den PC",
            pictureAppId: "steam",
            pictureAppName: "Steam Big Picture",
            pictureAppIsDesktop: false,
            pictureStillRunningAppId: "steam",
            pictureStillRunningAppName: "Steam Big Picture",
            pictureStatus: .stillRunning
        )
        let stillBanner = pictureBannerState(screenPlay: stillRunning)
        XCTAssertEqual(stillBanner?.text, "Steam Big Picture is still running.")
        XCTAssertEqual(stillBanner?.forceCloseConfirm?.title, "Force close Steam Big Picture?")
        XCTAssertEqual(stillBanner?.forceCloseConfirm?.message, "Unsaved progress in Steam Big Picture will be lost.")
        XCTAssertEqual(stillBanner?.forceCloseConfirm?.confirm, "Force close")
    }

    func testTelemetryHudFormatsFullAndCondensedPortraitLayouts() {
        let liveStats = ScreenStreamStats(
            width: 1920,
            height: 1080,
            fps: 60,
            latencyMs: 14,
            rttMs: 2,
            decodeMs: 3,
            bitsPerSecond: 24_500_000,
            lossPercent: 0.0,
            codec: "HEVC",
            captureStrategy: "Virtual",
            hasPicture: true
        )
        let posix = Locale(identifier: "en_US_POSIX")
        let hudFull = telemetryHudState(stats: liveStats, audioState: .soundOn, condensed: false, locale: posix)
        XCTAssertEqual(hudFull?.lines, [
            "1920×1080 · 60 fps",
            "HEVC · Virtual",
            "14 ms · RTT 2 ms · dec 3 ms",
            "24.5 Mbps · 0.0% loss · Sound on"
        ])
        let hudCompact = telemetryHudState(stats: liveStats, audioState: .soundOn, condensed: true, locale: posix)
        XCTAssertEqual(hudCompact?.lines, [
            "1920×1080 · 60 fps · HEVC",
            "14 ms · 24.5 Mbps · 0.0% loss"
        ])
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
