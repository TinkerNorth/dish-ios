// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation
import XCTest
@testable import DishEngine

/// The live stream's settings by the coordinator alone: the layers over the
/// test's own defaults, a screen no PC answers, a scripted Moonlight manager
/// that says which stream is up, hardware the test names and a debounce
/// fired by hand.
@MainActor
final class StreamSettingsCoordinatorTests: XCTestCase {

    private static let pc = "pc-debounce"
    private static let game = "game-1"

    @MainActor
    private struct Stage {
        let settings: StreamSettingsCoordinator
        let network: NetworkStack
        let ticker: ManualTicker

        var pending: Bool {
            settings.quickSettingsDebouncePending.state
        }

        var resolved: StreamQuickSettings {
            settings.layers.resolved(for: StreamSettingsCoordinatorTests.pc, appId: StreamSettingsCoordinatorTests.game)
        }
    }

    private func makeStage(
        hardware: FakeHardwareCaps = FakeHardwareCaps(codecs: ["hevc", "h264"], chroma444: false),
        audio: FakeAudioOutput = FakeAudioOutput(channels: 2, deviceName: "")
    ) throws -> Stage {
        let defaults = try TestDefaults.fresh(self)
        let network = TestNetwork.stack(defaults: defaults)
        let ticker = ManualTicker()
        let settings = StreamSettingsCoordinator(
            layers: StreamSettingsLayers(stores: StreamSettingsStores(defaults: defaults)),
            screen: .quiet(),
            network: network,
            hardwareCaps: hardware,
            audioOutput: audio,
            debounceTicker: ticker
        )
        network.moonlight.activeVideoHostId = Self.pc
        network.moonlight.activeVideoAppId = Self.game
        return Stage(settings: settings, network: network, ticker: ticker)
    }

    // MARK: - The debounce

    func testASteppedSettingIsPendingUntilTheTickerFires() throws {
        let stage = try makeStage()
        XCTAssertFalse(stage.pending)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        XCTAssertTrue(stage.pending)
        XCTAssertEqual(stage.ticker.starts, [StreamSettingsCoordinator.liveDebounceSeconds])
        XCTAssertEqual(stage.resolved.bitrate, .auto, "a stepped setting is not applied before the ticker fires")

        stage.ticker.fire()
        XCTAssertFalse(stage.pending, "nothing is pending once the ticker has fired")
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.resolved.bitrate, .mbps50)
    }

    func testRapidStepsAreOneWaitAndTheLastOneIsApplied() throws {
        let stage = try makeStage()

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps35 })
        XCTAssertFalse(stage.settings.layers.hasLive(for: Self.pc))
        stage.ticker.fire()

        XCTAssertEqual(stage.resolved.bitrate, .mbps35)
    }

    func testACancelDropsThePendingStepAndAFlushAppliesIt() throws {
        let stage = try makeStage()

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps35 })
        stage.settings.perform(.cancelDebounced)
        XCTAssertFalse(stage.pending)
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.resolved.bitrate, .auto)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps20 })
        stage.settings.perform(.flushDebounced)
        XCTAssertFalse(stage.pending)
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.resolved.bitrate, .mbps20)

        stage.settings.scheduleDebouncedQuickSettings { $0.bitrate = .mbps10 }
        stage.settings.cancelDebouncedQuickSettings()
        stage.settings.flushDebouncedQuickSettings()
        XCTAssertEqual(stage.resolved.bitrate, .mbps20, "a flush with nothing pending applies nothing")
    }

    /// The sequence that left the Apple TV drawer stale: a step the ticker
    /// applied, then "Reset video to default". Nothing may be pending after
    /// either, or the drawer keeps the value that was reset.
    func testResetVideoAfterAnAppliedStepClearsTheOverrideAndLeavesNothingPending() throws {
        let stage = try makeStage()

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        stage.ticker.fire()
        XCTAssertTrue(stage.settings.layers.hasLive(.video, for: Self.pc))
        XCTAssertFalse(stage.pending)

        stage.settings.perform(.resetVideo)
        XCTAssertEqual(stage.resolved.bitrate, .auto)
        XCTAssertFalse(stage.settings.layers.hasLive(.video, for: Self.pc))
        XCTAssertFalse(stage.pending)
    }

    func testResetVideoDropsAStepThatIsStillPending() throws {
        let stage = try makeStage()

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        stage.settings.resetActiveVideoQuickSettings()
        XCTAssertFalse(stage.pending)
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.resolved.bitrate, .auto)
    }

    /// A pending step is the active stream's: clearing what another PC's
    /// session left behind does not drop it.
    func testClearingAnotherPCsLiveOverridesLeavesTheActiveStreamsPendingStep() throws {
        let stage = try makeStage()

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        stage.settings.clearLiveSessionOverrides(for: "another-pc")
        XCTAssertTrue(stage.pending, "another PC's session ending is not this stream's")
        XCTAssertTrue(stage.ticker.running)
        stage.ticker.fire()
        XCTAssertEqual(stage.resolved.bitrate, .mbps50)

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps35 })
        stage.settings.clearLiveSessionOverrides(for: Self.pc)
        XCTAssertFalse(stage.pending, "the active stream's own session ending drops its step")
        XCTAssertFalse(stage.ticker.running)
        XCTAssertEqual(stage.resolved.bitrate, .auto, "and its live overrides with it")
    }

    func testAStepWithNoStreamLeftToApplyToIsDroppedWithTheOverrides() throws {
        let stage = try makeStage()

        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        stage.network.moonlight.activeVideoHostId = nil
        stage.settings.clearLiveSessionOverrides(for: Self.pc)
        XCTAssertFalse(stage.pending)
        XCTAssertFalse(stage.ticker.running)
    }

    func testThePendingFactIsObserved() throws {
        let stage = try makeStage()

        let invalidated = AtomicBool(false)
        withObservationTracking {
            _ = stage.settings.quickSettingsDebouncePending.state
        } onChange: {
            invalidated.set(true)
        }
        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps50 })
        XCTAssertTrue(invalidated.get(), "a view that reads the pending fact must be told when a step is scheduled")
    }

    // MARK: - The live session's layer

    func testAChangeGoesToTheLiveLayerOfTheStreamThatIsUpAndToNoneWithoutOne() throws {
        let stage = try makeStage()
        XCTAssertEqual(stage.settings.activePictureStreamPcId, Self.pc)
        XCTAssertEqual(stage.settings.activePictureStreamAppId, Self.game)

        stage.settings.updateActivePictureQuickSettings { $0.frameRate = .fps120 }
        XCTAssertEqual(stage.settings.layers.live.state[Self.pc]?.frameRate, .fps120)
        XCTAssertEqual(stage.settings.layers.sparse(for: Self.pc), .empty, "what the session changed is not saved")

        stage.settings.updateActivePictureQuickSettings { $0.frameRate = .auto }
        XCTAssertFalse(stage.settings.layers.hasLive(for: Self.pc), "a change back to what is stored leaves no live layer")

        stage.network.moonlight.activeVideoHostId = nil
        stage.settings.updateActivePictureQuickSettings { $0.frameRate = .fps120 }
        XCTAssertEqual(stage.settings.layers.live.state, [:])
        XCTAssertNil(stage.settings.activePictureStreamAppId)
    }

    func testThePictureAndTheSoundAreSavedAndResetApart() throws {
        let stage = try makeStage()
        stage.settings.perform(.update {
            $0.frameRate = .fps120
            $0.audio = .surround51
        })

        stage.settings.perform(.saveVideoForCurrentPc)
        XCTAssertEqual(stage.settings.layers.sparse(for: Self.pc).frameRate, .fps120)
        XCTAssertNil(stage.settings.layers.sparse(for: Self.pc).audio)
        XCTAssertFalse(stage.settings.layers.hasLive(.video, for: Self.pc))
        XCTAssertTrue(stage.settings.layers.hasLive(.audio, for: Self.pc))

        stage.settings.perform(.saveAudioForCurrentGame)
        XCTAssertEqual(stage.settings.layers.gameSparse(for: Self.pc, appId: Self.game).audio, .surround51)
        XCTAssertFalse(stage.settings.layers.hasLive(for: Self.pc))

        stage.settings.perform(.update {
            $0.codec = .h264
            $0.audio = .stereo
        })
        stage.settings.perform(.saveVideoForCurrentGame)
        stage.settings.perform(.saveAudioForCurrentPc)
        XCTAssertEqual(stage.settings.layers.gameSparse(for: Self.pc, appId: Self.game).codec, .h264)
        XCTAssertEqual(stage.settings.layers.sparse(for: Self.pc).audio, .stereo)

        stage.settings.perform(.update { $0.audio = .surround71 })
        stage.settings.perform(.resetAudio)
        XCTAssertFalse(stage.settings.layers.hasLive(.audio, for: Self.pc))
        stage.settings.perform(.update { $0.audio = .surround71 })
        stage.settings.resetActiveAudioQuickSettings()
        XCTAssertFalse(stage.settings.layers.hasLive(for: Self.pc))
    }

    func testNothingIsSavedWithoutAStream() throws {
        let stage = try makeStage()
        stage.settings.perform(.update { $0.frameRate = .fps120 })
        stage.network.moonlight.activeVideoHostId = nil

        stage.settings.saveActiveSettingsForCurrentPc(.video)
        stage.settings.saveActiveSettingsForCurrentGame(.video)

        XCTAssertEqual(stage.settings.layers.sparse(for: Self.pc), .empty)
        XCTAssertEqual(stage.settings.layers.customAppIds(for: Self.pc), [])
    }

    func testForgettingAPCTakesItsStoredSettingsItsLiveLayerAndItsPendingStep() throws {
        let stage = try makeStage()
        stage.settings.layers.update(for: Self.pc) { $0.frameRate = .fps90 }
        stage.settings.layers.updateGame(for: Self.pc, appId: Self.game) { $0.codec = .h264 }
        stage.settings.perform(.update { $0.bitrate = .mbps50 })
        stage.settings.perform(.updateDebounced { $0.bitrate = .mbps35 })

        stage.settings.removeAllSettings(for: Self.pc)

        XCTAssertEqual(stage.settings.layers.sparse(for: Self.pc), .empty)
        XCTAssertEqual(stage.settings.layers.customAppIds(for: Self.pc), [])
        XCTAssertFalse(stage.settings.layers.hasLive(for: Self.pc))
        XCTAssertFalse(stage.pending)
    }

    // MARK: - What a change sets in motion

    func testAChangeOfTheSessionsModeIsToldAndAnotherChangeIsNot() throws {
        let stage = try makeStage()
        var pcs: [String] = []
        var modes: [SessionInputMode?] = []
        stage.settings.onSessionModeChanged = { pcId, mode in
            pcs.append(pcId)
            modes.append(mode)
        }

        stage.settings.perform(.update { $0.bitrate = .mbps50 })
        XCTAssertEqual(pcs, [])
        stage.settings.perform(.update { $0.sessionMode = .desktop })
        XCTAssertEqual(pcs, [Self.pc])
        XCTAssertEqual(modes, [.desktop])

        let before = stage.resolved
        var after = before
        after.sessionMode = .auto
        stage.settings.dispatchLiveStreamReconfigure(from: before, to: after, pcId: Self.pc)
        XCTAssertEqual(modes, [.desktop, nil], "back to auto leaves the mode to the app that runs")
    }

    func testPickingASoundSourceCountsAsUsingTheBarEvenWhereThePCCannotSwitchIt() throws {
        let stage = try makeStage()
        var interactions = 0
        stage.settings.onOverlayInteraction = { interactions += 1 }

        stage.settings.setAudioStreamSource(.appProcess, for: Self.pc)

        XCTAssertEqual(interactions, 1)
    }

    // MARK: - Facts

    func testTheCapabilityGateIsTheDevicesAsItsPortDescribesIt() throws {
        let every = try makeStage(hardware: FakeHardwareCaps(codecs: ["av1", "hevc", "h264"], av1: true, chroma444: true))
        let all = every.settings.streamCapabilityGate(for: nil)
        XCTAssertEqual([all.supportsAv1, all.supportsHevc, all.supportsChroma444], [true, true, true])
        XCTAssertEqual(every.settings.streamCapabilityGate(for: Self.pc), all, "a PC that told nothing about itself narrows nothing")
        XCTAssertEqual(every.settings.streamCapabilityGate(for: MoonlightHostStore.hostId(address: "10.0.0.9")), all)

        let plain = try makeStage(hardware: FakeHardwareCaps(codecs: ["h264"], chroma444: true))
        let none = plain.settings.streamCapabilityGate()
        XCTAssertEqual([none.supportsAv1, none.supportsHevc, none.supportsChroma444], [false, false, false])
    }

    func testAPCsSettingsFactsCarryItsLayersTheDisplayAndTheGate() throws {
        let stage = try makeStage()
        stage.settings.layers.updateGlobal { $0.frameRate = .fps60 }
        stage.settings.layers.update(for: Self.pc) { $0.codec = .h264 }

        let facts = stage.settings.pcStreamSettingsFacts(for: Self.pc)

        XCTAssertEqual(facts.current.codec, .h264)
        XCTAssertEqual(facts.current.frameRate, .fps60)
        XCTAssertEqual(facts.sparse.codec, .h264)
        XCTAssertNil(facts.sparse.frameRate)
        XCTAssertEqual(facts.inherited.frameRate, .fps60)
        XCTAssertEqual(facts.display, stage.settings.displayMetrics)
        XCTAssertEqual(facts.capabilityGate, stage.settings.streamCapabilityGate(for: Self.pc))
    }

    func testAMoonlightLaunchIsConfiguredFromTheResolvedSettingsAndTheDevice() throws {
        let stage = try makeStage(
            hardware: FakeHardwareCaps(codecs: ["av1", "hevc", "h264"], av1: true, chroma444: false),
            audio: FakeAudioOutput(channels: 6, deviceName: "AVR")
        )
        let host = MoonlightHostStore.hostId(address: "10.0.0.9")
        stage.settings.layers.update(for: host) {
            $0.frameRate = .fps60
            $0.displayStrategy = .virtual
            $0.doubleRefresh = true
        }

        let launch = stage.settings.resolveMoonlightLaunchParameters(hostId: host, appId: "42")

        XCTAssertEqual(launch.config.fps, 60)
        XCTAssertTrue(launch.virtualDisplay)
        XCTAssertTrue(launch.doubleRefresh)
    }

    // MARK: - One-tap fixes

    func testEachFixChangesTheOneSettingItNamesOrAsksForAReconnect() throws {
        let stage = try makeStage()
        var reconnects: [String] = []
        stage.settings.onReconnectRequested = { reconnects.append($0) }
        stage.settings.perform(.update { $0.bitrate = .mbps50 })

        stage.settings.applyActivePictureDiagnosticFix(.sustainedPacketLoss(lossPercent: 8))
        XCTAssertEqual(stage.resolved.bitrate, .mbps35)
        XCTAssertEqual(stage.resolved.bitrateMbps, 35)

        stage.settings.applyStreamDiagnosticFix(.headlessDisplayOff, for: Self.pc)
        XCTAssertEqual(stage.resolved.displayStrategy, .virtual)

        stage.settings.applyStreamDiagnosticFix(.decoderFallbackToH264(failedCodec: "hevc"), for: Self.pc)
        XCTAssertEqual(stage.resolved.codec, .h264)

        stage.settings.applyStreamDiagnosticFix(.udpPortBlocked(port: 9876), for: Self.pc)
        XCTAssertEqual(reconnects, [Self.pc])

        stage.network.moonlight.activeVideoHostId = nil
        stage.settings.applyActivePictureDiagnosticFix(.udpPortBlocked(port: 9876))
        XCTAssertEqual(reconnects, [Self.pc], "with no stream there is nothing to fix")
    }

    func testAStreamThatHasNothingWrongOffersNoFix() throws {
        let stage = try makeStage()

        XCTAssertNil(stage.settings.activeStreamDiagnosticFix(for: PcScreenFact(id: Self.pc, pcName: "Den PC")))
    }
}
