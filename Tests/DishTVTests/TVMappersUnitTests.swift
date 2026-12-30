// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import Foundation
import XCTest

/// Deterministic unit tests for pure tvOS page, overlay, quick-settings, and
/// audio-stream mappers under `Sources/DishTV/Mappers/`.
final class TVMappersUnitTests: XCTestCase {

    private let words = L10n.app

    private var samplePc: ConnectionFact {
        ConnectionFact(
            id: "pc-1",
            name: "Desk PC",
            address: "192.168.1.50",
            kind: .satellite,
            state: .online(latencyMs: 3, controllers: 1),
            boundControllerIds: ["pad-1"]
        )
    }

    private var sampleGame: ScreenAppDto {
        ScreenAppDto(
            id: "hades2",
            kind: "game",
            name: "Hades II",
            running: true,
            source: "steam",
            releaseYear: 2025,
            genres: ["Action"]
        )
    }

    func testShellFocusOwnershipAndEventMessages() {
        XCTAssertTrue(tvShellOwnsFocus(isStreaming: false, hasActiveModal: false))
        XCTAssertFalse(tvShellOwnsFocus(isStreaming: true, hasActiveModal: false))
        XCTAssertTrue(tvShellOwnsFocus(isStreaming: true, hasActiveModal: true))
        XCTAssertEqual(
            tvMultiStreamErrorMessage(code: ProtocolConstants.v8ErrorStreamLimitReached, words: words),
            words.virtualDisplayLimitReached
        )
        XCTAssertEqual(
            tvMultiStreamErrorMessage(code: ProtocolConstants.v8ErrorVirtualDisplayDriverOutdated, words: words),
            words.startNewScreenDriverOutdated
        )
        XCTAssertEqual(
            tvMultiStreamErrorMessage(code: "UNKNOWN_CODE", words: words),
            words.couldntShowTheScreen
        )
        XCTAssertEqual(
            tvSoundEndedMessage(pcName: "Living Room", reason: .adminStopped, words: words),
            words.stoppedOnPcMessage("Living Room")
        )
    }

    func testHomeAndAllAppsMappersBuildLanesAndLibraryTiles() {
        let pc = samplePc
        let pad = ControllerFact(
            id: "pad-1",
            name: "DualSense",
            link: .bluetooth,
            batteryPercent: 80,
            connected: true,
            destination: DestinationFact(id: pc.id, name: pc.name, health: .online),
            family: .dualSense,
            emulateAs: .dualSense
        )
        let home = tvHomePageState(
            paired: [pc],
            homeCards: HomePlayCardsFacts(),
            wakingPcIds: [],
            controllers: [pad],
            macResolver: { _ in true },
            words: words
        )
        XCTAssertEqual(home.boundControllers.map(\.id), ["pad-1"])
        XCTAssertFalse(home.showNoControllersFooter)

        let query = TVLibraryQuery(searchQuery: "", filter: .all, sort: .recommended, focusedAppId: "hades2")
        let allApps = tvAllAppsPageState(
            pcId: pc.id,
            paired: [pc],
            homeCards: HomePlayCardsFacts(),
            rawApps: [sampleGame],
            customIds: ["hades2"],
            scanning: false,
            query: query,
            words: words
        )
        XCTAssertEqual(allApps.pcName, "Desk PC")
        XCTAssertEqual(allApps.focusedTile?.appId, "hades2")
        XCTAssertEqual(tvNextLibrarySort(after: .nameAscending), .recommended)
    }

    func testGameDetailAndConnectionDetailMappersValidateAndDeriveCtas() {
        let pc = samplePc
        let detail = tvGameDetailPageState(
            pcId: pc.id,
            appId: "hades2",
            paired: [pc],
            homeCards: HomePlayCardsFacts(),
            apps: [sampleGame],
            now: Date(),
            words: words
        )
        XCTAssertEqual(detail.title, "Hades II")
        XCTAssertTrue(detail.isRunning)
        XCTAssertFalse(detail.metadata.isEmpty)

        let connDetail = tvConnectionDetailPageState(
            pcId: pc.id,
            paired: [pc],
            found: [],
            homeCards: HomePlayCardsFacts(),
            power: PcPowerFacts(hasLearnedMac: true, isWaking: false, hasDualProtocolPeer: false),
            words: words
        )
        XCTAssertTrue(connDetail.online)
        XCTAssertTrue(connDetail.hasLearnedMac)
        XCTAssertNil(tvAddPcValidationError("192.168.1.50", words: words))
        XCTAssertNotNil(tvAddPcValidationError("fe80::1", words: words))
        XCTAssertTrue(tvCanSubmitAddPc(probing: false, address: "192.168.1.50"))
        XCTAssertFalse(tvCanSubmitAddPc(probing: true, address: "192.168.1.50"))
    }

    func testSystemPageMappersFormatControllersDeadzonesAndDiagnostics() {
        let physical = ControllerFact(
            id: "pad-1",
            name: "Xbox Pad",
            link: .bluetooth,
            batteryPercent: 85,
            connected: true,
            destination: nil,
            family: .xbox,
            emulateAs: .xboxWireless
        )
        let onScreen = ControllerFact(
            id: onScreenSlotId,
            name: "On-Screen",
            link: .onScreen,
            batteryPercent: nil,
            connected: true,
            destination: nil
        )
        let rows = tvControllerRows(controllers: [physical, onScreen], words: words)
        XCTAssertEqual(rows.map(\.id), ["pad-1"])
        XCTAssertEqual(rows.first?.batteryText, words.batteryPercent(85))
        XCTAssertEqual(tvNextDeadzone(after: 10), 15)
        XCTAssertEqual(tvNextDeadzone(after: 25), 0)
        XCTAssertEqual(tvDisplayedAppleTVName("", words: words), words.appleTV)
        XCTAssertEqual(tvCalibratedLatencyText(12, words: words), words.latency(12))
        XCTAssertEqual(tvLocalNetworkStatusText(.denied, words: words), words.localNetworkDenied)
        XCTAssertEqual(tvLicenseNoticeText(nil, words: words), words.licenseManifestUnreadable)
    }

    func testQuickSettingsMapperDistinguishesFastPath1AndPendingApply() {
        let base = StreamQuickSettings.defaults
        var draft = base
        draft.bitrate = .mbps50
        let fastPath1 = tvQuickSettingsDrawerState(
            current: base,
            draft: draft,
            display: ScreenDisplayMetrics(),
            isMoonlight: false,
            isDebouncePending: false,
            words: words
        )
        XCTAssertTrue(fastPath1.isFastPath1Eligible)
        XCTAssertFalse(fastPath1.hasPendingApply)

        draft.resolution = .p1080
        let fastPath2 = tvQuickSettingsDrawerState(
            current: base,
            draft: draft,
            display: ScreenDisplayMetrics(),
            isMoonlight: false,
            isDebouncePending: false,
            words: words
        )
        XCTAssertTrue(fastPath2.hasPendingApply)
    }

    private var sampleAudioFacts: AudioStreamFacts {
        AudioStreamFacts(
            hostSupportsSound: true,
            speaksProtocol8: true,
            audioOn: .selfDevice,
            audioRouteV8: .both,
            audioSourceV8: .appProcess,
            locallyMuted: false,
            activeStrategy: "virtual_sink",
            strategyLockedByHost: false,
            hostPeriodMs: 5.0,
            bitrateKbps: 256,
            channels: 6,
            capturedChannels: 2,
            recovering: false,
            outputDeviceName: "HDMI",
            hardwareMaxOutputChannels: 8,
            isMoonlight: false
        )
    }

    func testAudioHealthMapperDetectsChannelMismatch() {
        let health = AudioHealthMetrics(
            isRunning: true,
            isPlaying: true,
            locallyMuted: false,
            channels: 6,
            hardwareOutputChannels: 6,
            bufferedFrames: 480,
            targetDepthFrames: 720,
            underrunFrames: 2,
            overrunFrames: 0,
            hardwareBurstFrames: 240,
            driftRate: 1.0,
            outputDeviceName: "HDMI",
            hardwareMaxOutputChannels: 8,
            frameDurationMs: 5.0
        )
        let healthState = tvAudioHealthState(facts: sampleAudioFacts, health: health, requestedAudio: .surround51, words: words)
        XCTAssertNotNil(healthState.mismatchText)
        XCTAssertEqual(tvAudioLayoutText(8), "7.1")
        XCTAssertEqual(tvShiftedOption(1, by: -1, in: [1, 2, 3]), 3)
    }

    func testAudioStreamDrawerMapperDerivesRoutingAndPendingApply() {
        let drawerState = tvAudioStreamDrawerState(
            facts: sampleAudioFacts,
            currentSettings: .defaults,
            draftAudio: .surround51,
            draftStrategy: .virtualSink,
            words: words
        )
        XCTAssertTrue(drawerState.hasPendingApply)
        XCTAssertTrue(drawerState.showAudioSource)
        XCTAssertEqual(drawerState.currentRoute, .both)
        XCTAssertEqual(drawerState.currentSource, .appProcess)
    }

    func testPlayCoverAndCommandOverlayMappersDeriveChromeAndEscalation() {
        var stack = PlayOverlayStack()
        _ = reducePlayOverlay(&stack, .summonCommandBar(initialFocus: .quickSettings))
        var facts = ScreenPlayFacts()
        facts.activePicturePcId = "pc-1"
        facts.activePicturePcName = "Living Room PC"
        facts.pictureAppId = "hades2"
        facts.pictureAppName = "Hades II"
        facts.pictureOverlayVisible = true
        facts.picturePlayOverlayStack = stack
        facts.pictureStatus = .stillRunning
        facts.pictureStillRunningAppId = "hades2"
        facts.pictureStillRunningAppName = "Hades II"

        let chrome = tvPlayCoverChromeState(screenPlay: facts, words: words)
        XCTAssertEqual(chrome.pcId, "pc-1")
        XCTAssertTrue(chrome.overlayVisible)
        XCTAssertTrue(chrome.banner?.showForceClose == true)
        XCTAssertTrue(chrome.canSaveForGame)

        let overlay = tvCommandOverlayState(screenPlay: facts, showSwitchAppStrip: false, words: words)
        XCTAssertEqual(overlay.closeableAppId, "hades2")
        XCTAssertTrue(overlay.isForceCloseEscalated)
    }

    func testRosterDrawerMapperDerivesSelectionAdminControlsAndPanicTitle() {
        let roster = MultiStreamFacts(
            enabled: true,
            isAdmin: true,
            panicMuted: true,
            displays: [HostDisplayDto(id: "d1", name: "Main", width: 1920, height: 1080, refreshHz: 60, primary: true)],
            roster: [
                StreamRosterEntryDto(
                    streamId: "1",
                    deviceId: "tv",
                    deviceName: "Apple TV",
                    displayId: "d1",
                    inputPolicy: .interactive,
                    isSelf: true
                ),
                StreamRosterEntryDto(
                    streamId: "2",
                    deviceId: "guest",
                    deviceName: "iPad",
                    displayId: "d1",
                    inputPolicy: .viewOnly,
                    pendingApproval: true
                )
            ]
        )
        let rosterState = tvRosterDrawerState(facts: roster, words: words)
        XCTAssertEqual(rosterState.displays.first?.selected, true)
        XCTAssertEqual(rosterState.entries.last?.showAdminControls, true)
        XCTAssertEqual(rosterState.entries.last?.policyText, words.inputPolicyPendingApproval)
        XCTAssertEqual(rosterState.panicButtonTitle, words.unmuteGuestsAction)
    }
}
