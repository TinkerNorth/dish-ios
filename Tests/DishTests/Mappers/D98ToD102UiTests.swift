// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import DishEngine
import DishSharedUI
import Metal
import XCTest
@testable import Dish

/// Verifies D-97..D-102 UI mappers & Metal surface invariants: double-buffered
/// swapchain (`maximumDrawableCount == 2`), off-main RT render thread binding,
/// YUV 4:4:4 10-bit surface mode, top-bar muted badge, Game/Desktop overlay,
/// Quick Settings (6 Auto defaults), Wake/Sleep actions, and vendor pairing copy.
final class D98ToD102UiTests: XCTestCase {

    @MainActor
    func testPictureSurfaceConfiguresDoubleBufferingAndRealtimeRenderThread() {
        let source = PictureFrameSource(frames: PictureFrameMailbox(), cursor: CursorStateMailbox())
        let view = PictureMetalUIView(frameSource: source, maxFps: 120, active: true)
        XCTAssertEqual(view.metalLayerForTesting?.maximumDrawableCount, 2)
        XCTAssertEqual(view.metalLayerForTesting?.allowsNextDrawableTimeout, false)

        view.attachedToWindowOverrideForTesting = true
        view.didMoveToWindow()
        XCTAssertTrue(view.isDisplayLinkRunning)
        XCTAssertTrue(view.isUsingRealtimeRenderThread)

        view.updateDisplayRate(maxFps: 120, active: false)
        XCTAssertFalse(view.isUsingRealtimeRenderThread)
        XCTAssertFalse(view.isDisplayLinkRunning)
    }

    func testPictureSurfaceModeHandlesYuv444TenBit() {
        let mode = PictureMetalSurfaceMode.resolve(
            pixelFormat: kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
            isHdr10Flag: true,
            edrHeadroom: 4.0,
            preferBgr10a2: true
        )
        XCTAssertTrue(mode.usesTenBitInput)
        XCTAssertTrue(mode.isChroma444)
        XCTAssertEqual(mode.layerPixelFormat, .bgr10a2Unorm)
        XCTAssertTrue(mode.usesPqColorSpace)
    }

    func testOverlayShowsTopBarSoundBadgeDesktopModeQuickSettingsAndDiagnosticFix() {
        let picture = ActivePictureFacts(
            pcId: "den",
            pcName: "Den PC",
            appId: "desktop",
            appName: "Desktop",
            appIsDesktop: true,
            sessionInputMode: .desktop,
            desktopTouchStyle: .directTouch,
            quickSettings: .defaults,
            telemetryHudEnabled: true,
            telemetryHudMode: .compact,
            audioState: .soundOff
        )
        let overlay = PlayOverlayFacts(
            isOverlayVisible: true,
            soundHere: false,
            soundSupported: true,
            apps: [
                ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop", running: true),
                ScreenAppDto(id: "steam", kind: "steam", name: "Steam Big Picture", running: false)
            ],
            diagnosticFix: .sustainedPacketLoss(lossPercent: 8.2)
        )
        let state = playCoverState(
            play: nil,
            session: nil,
            picture: picture,
            overlay: overlay,
            screen: .picture,
            window: WindowFixture.phoneOnItsSide
        )
        XCTAssertEqual(state.picture?.overlay.topSoundBadge?.title, "Sound muted")
        XCTAssertEqual(state.picture?.overlay.inputModeTitle, "Desktop mode")
        XCTAssertEqual(state.picture?.overlay.switchableApps.count, 2)
        XCTAssertEqual(state.picture?.desktopOverlay?.isDirectTouch, true)
        XCTAssertEqual(state.picture?.telemetryCondensed, true)
        XCTAssertEqual(state.picture?.diagnosticBanner?.actionTitle, "Lower bitrate")
        XCTAssertFalse(state.picture?.overlay.quickSettings.canReset ?? true)
    }

    func testPcDetailShowsWakeWhenOfflineWithMacAndSleepWhenOnline() {
        let offline = ConnectionFact(
            id: "mid:pc1",
            name: "Den PC",
            address: "192.168.1.40",
            kind: .satellite,
            state: .offline(lastSeen: nil)
        )
        let offlinePage = pcDetailPageState(
            paired: [offline],
            now: Date(),
            controllers: [],
            hasLearnedMac: true,
            waking: false,
            id: offline.id
        )
        if case let .pc(detail) = offlinePage.content {
            XCTAssertEqual(detail.power?.wakeTitle, "Wake PC")
            XCTAssertNil(detail.power?.sleepTitle)
        } else {
            XCTFail("Expected PC detail")
        }

        let online = ConnectionFact(
            id: "mid:pc1",
            name: "Den PC",
            address: "192.168.1.40",
            kind: .satellite,
            state: .online(latencyMs: 5, controllers: 0)
        )
        let onlinePage = pcDetailPageState(paired: [online], now: Date(), controllers: [], id: online.id)
        if case let .pc(detail) = onlinePage.content {
            XCTAssertNil(detail.power?.wakeTitle)
            XCTAssertEqual(detail.power?.sleepTitle, "Put PC to sleep")
        } else {
            XCTFail("Expected PC detail")
        }
    }

    func testVendorAccurateMoonlightPairingCopyAndWebUiLink() {
        let host = MoonlightHost(name: "LivingRoom", address: "192.168.1.60", vendorKind: .apollo)
        let pairing = OpenMoonlightPairing(host: host, pin: "4821", inFlight: true, failure: nil)
        let state = pairSheetState(pairing: nil, moonlightPairing: pairing, serverId: host.id, deviceName: "", typed: "")
        if case let .moonlight(card) = state {
            XCTAssertEqual(card.prompt, "Enter 4821 in Apollo’s PIN page on your PC.")
            XCTAssertEqual(card.webUiLink?.url?.absoluteString, "https://192.168.1.60:47990")
        } else {
            XCTFail("Expected moonlight pair sheet state")
        }
    }
}
