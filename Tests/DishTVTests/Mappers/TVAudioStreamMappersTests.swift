// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import Foundation
import XCTest

/// The Apple TV Audio stream drawer and its health rows: what each row says
/// and in which colour, for a Satellite PC and for a Moonlight host.
final class TVAudioStreamMappersTests: XCTestCase {

    private let words = L10n.app

    private func health(
        isPlaying: Bool = false,
        locallyMuted: Bool = false,
        channels: Int = 2,
        bufferedFrames: Int = 0,
        underrunFrames: Int = 0,
        outputDeviceName: String = "",
        hardwareMaxOutputChannels: Int = 2,
        frameDurationMs: Double = 5.0
    ) -> AudioHealthMetrics {
        AudioHealthMetrics(
            isRunning: isPlaying,
            isPlaying: isPlaying,
            locallyMuted: locallyMuted,
            channels: channels,
            hardwareOutputChannels: channels,
            bufferedFrames: bufferedFrames,
            targetDepthFrames: 720,
            underrunFrames: underrunFrames,
            overrunFrames: 0,
            hardwareBurstFrames: 240,
            driftRate: 1.0,
            outputDeviceName: outputDeviceName,
            hardwareMaxOutputChannels: hardwareMaxOutputChannels,
            frameDurationMs: frameDurationMs
        )
    }

    private func rows(_ facts: AudioStreamFacts, _ health: AudioHealthMetrics) -> [String: TVAudioHealthState.Row] {
        let state = tvAudioHealthState(facts: facts, health: health, requestedAudio: .auto, words: words)
        return Dictionary(uniqueKeysWithValues: state.rows.map { ($0.id, $0) })
    }

    private func tenths(_ value: Double) -> String {
        String(format: "%.1f", locale: .current, value)
    }

    // MARK: - Layout and stepping

    func testTheLayoutIsNamedByItsChannelCount() {
        XCTAssertEqual(tvAudioLayoutText(8), "7.1")
        XCTAssertEqual(tvAudioLayoutText(6), "5.1")
        XCTAssertEqual(tvAudioLayoutText(2), "2.0")
        XCTAssertEqual(tvAudioLayoutText(0), "2.0", "anything else is drawn as stereo")
    }

    func testAMutedPresetIsStagedAsAutoAndEveryOtherPresetAsItself() {
        XCTAssertEqual(tvAudioNormalizedPreset(.mute), .auto)
        for preset in StreamAudioPreset.selectableCases {
            XCTAssertEqual(tvAudioNormalizedPreset(preset), preset)
        }
    }

    func testAnOptionStepsBothWaysAndWrapsAtEitherEnd() {
        XCTAssertEqual(tvShiftedOption(2, by: 1, in: [1, 2, 3]), 3)
        XCTAssertEqual(tvShiftedOption(3, by: 1, in: [1, 2, 3]), 1)
        XCTAssertEqual(tvShiftedOption(1, by: -1, in: [1, 2, 3]), 3)
        XCTAssertEqual(tvShiftedOption(9, by: 1, in: [1, 2, 3]), 2, "an option outside the list steps from the first")
        XCTAssertEqual(tvShiftedOption(9, by: 1, in: [Int]()), 9, "an empty list leaves the option as it is")
    }

    // MARK: - Health rows

    func testTheStatusRowSaysWhatTheSoundIsDoingInOrderOfPrecedence() {
        let playing = health(isPlaying: true)
        let cases: [(AudioStreamFacts, AudioHealthMetrics, String)] = [
            (AudioStreamFacts(audioOn: .selfDevice, locallyMuted: true, recovering: true), playing, words.audioRecoveringStatus),
            (AudioStreamFacts(audioOn: .selfDevice, locallyMuted: true), playing, words.audioMutedLocallyStatus),
            (AudioStreamFacts(audioOn: .selfDevice), health(isPlaying: true, locallyMuted: true), words.audioMutedLocallyStatus),
            (AudioStreamFacts(audioOn: .otherDevice), playing, words.onAnotherDevice),
            (AudioStreamFacts(audioOn: .none), playing, words.soundOff),
            (AudioStreamFacts(audioOn: .selfDevice), playing, words.audioPlayingStatus),
            (AudioStreamFacts(audioOn: .selfDevice), health(bufferedFrames: 96), words.audioPlayingStatus),
            (AudioStreamFacts(audioOn: .selfDevice), health(), words.audioWaitingStatus)
        ]
        for (facts, metrics, text) in cases {
            XCTAssertEqual(rows(facts, metrics)["status"]?.value, text)
        }
    }

    func testAMoonlightHostHasNoSoundElsewhereAndNoSoundOffStatus() {
        let elsewhere = AudioStreamFacts(audioOn: .otherDevice, isMoonlight: true)
        XCTAssertEqual(rows(elsewhere, health(isPlaying: true))["status"]?.value, words.audioPlayingStatus)
        XCTAssertEqual(rows(elsewhere, health(isPlaying: true))["status"]?.color, DishTheme.success)
        let off = AudioStreamFacts(audioOn: .none, isMoonlight: true)
        XCTAssertEqual(rows(off, health())["status"]?.value, words.audioWaitingStatus)
    }

    func testTheStatusColourWarnsPlaysOrWaits() {
        let here = AudioStreamFacts(audioOn: .selfDevice)
        XCTAssertEqual(rows(AudioStreamFacts(audioOn: .selfDevice, recovering: true), health())["status"]?.color, DishTheme.warning)
        XCTAssertEqual(rows(AudioStreamFacts(audioOn: .selfDevice, locallyMuted: true), health())["status"]?.color, DishTheme.warning)
        XCTAssertEqual(rows(here, health(locallyMuted: true))["status"]?.color, DishTheme.warning)
        XCTAssertEqual(rows(AudioStreamFacts(audioOn: .otherDevice), health())["status"]?.color, DishTheme.warning)
        XCTAssertEqual(rows(here, health(isPlaying: true))["status"]?.color, DishTheme.success)
        XCTAssertEqual(rows(here, health(bufferedFrames: 48))["status"]?.color, DishTheme.success)
        XCTAssertEqual(rows(here, health())["status"]?.color, DishTheme.muted)
    }

    func testTheFormatRowTakesThePlayersChannelsWhilePlayingAndTheStreamsOtherwise() {
        let facts = AudioStreamFacts(audioOn: .selfDevice, bitrateKbps: 256, channels: 6)
        XCTAssertEqual(
            rows(facts, health(isPlaying: true, channels: 8))["format"]?.value,
            ["Opus", "48 kHz", "5 ms", "7.1", "256 kbps"].joined(separator: lineSeparator)
        )
        XCTAssertEqual(
            rows(facts, health(channels: 8))["format"]?.value,
            ["Opus", "48 kHz", "5 ms", "5.1", "256 kbps"].joined(separator: lineSeparator),
            "a player that is not playing does not speak for the stream"
        )
        XCTAssertEqual(
            rows(AudioStreamFacts(audioOn: .selfDevice), health(isPlaying: true, channels: 0, frameDurationMs: 2.4))["format"]?.value,
            ["Opus", "48 kHz", "5 ms", "2.0"].joined(separator: lineSeparator),
            "no bitrate leaves its part out, and a frame is never shown under 5 ms"
        )
        XCTAssertEqual(
            rows(facts, health(frameDurationMs: 10))["format"]?.value,
            ["Opus", "48 kHz", "10 ms", "5.1", "256 kbps"].joined(separator: lineSeparator)
        )
    }

    func testTheDeviceRowPrefersThePlayersNameAndGoesWhenNeitherKnowsOne() {
        let named = AudioStreamFacts(audioOn: .selfDevice, outputDeviceName: "HDMI", hardwareMaxOutputChannels: 6)
        XCTAssertEqual(rows(named, health())["device"]?.value, "HDMI (5.1)")
        XCTAssertEqual(
            rows(named, health(outputDeviceName: "AirPods", hardwareMaxOutputChannels: 8))["device"]?.value,
            "AirPods (7.1)",
            "the larger of the two channel counts is the hardware's"
        )
        XCTAssertNil(rows(AudioStreamFacts(audioOn: .selfDevice), health())["device"])
    }

    func testTheCaptureRowNamesTheStrategyASatelliteUsesAndItsPeriod() {
        let virtual = AudioStreamFacts(audioOn: .selfDevice, activeStrategy: "virtual_sink", hostPeriodMs: 2.5)
        XCTAssertEqual(
            rows(virtual, health())["capture"]?.value,
            [words.virtualSound, "\(tenths(2.5)) ms"].joined(separator: lineSeparator)
        )
        let shared = AudioStreamFacts(audioOn: .selfDevice, activeStrategy: "loopback_shared")
        XCTAssertEqual(rows(shared, health())["capture"]?.value, words.sharedSpeakers, "no period leaves the strategy alone")
        let zeroPeriod = AudioStreamFacts(audioOn: .selfDevice, activeStrategy: "loopback_shared", hostPeriodMs: 0)
        XCTAssertEqual(rows(zeroPeriod, health())["capture"]?.value, words.sharedSpeakers)
        XCTAssertNil(rows(AudioStreamFacts(audioOn: .selfDevice, activeStrategy: "something_new"), health())["capture"])
        XCTAssertNil(rows(AudioStreamFacts(audioOn: .selfDevice), health())["capture"])
        let moonlight = AudioStreamFacts(audioOn: .selfDevice, activeStrategy: "virtual_sink", isMoonlight: true)
        XCTAssertNil(rows(moonlight, health())["capture"], "a Moonlight host reports no capture strategy")
    }

    func testTheBufferBurstAndUnderrunRowsReadThePlayer() {
        let drawn = rows(AudioStreamFacts(audioOn: .selfDevice), health(bufferedFrames: 480, underrunFrames: 3))
        XCTAssertEqual(drawn["buffer"]?.value, "\(tenths(10)) / \(tenths(15)) ms")
        XCTAssertEqual(drawn["burst"]?.value, "\(tenths(5)) ms")
        XCTAssertEqual(drawn["underruns"]?.value, "3")
        XCTAssertEqual(drawn["underruns"]?.color, DishTheme.warning)
        XCTAssertEqual(rows(AudioStreamFacts(audioOn: .selfDevice), health())["underruns"]?.color, DishTheme.onSurface)
    }

    func testTheRowsComeInOneOrder() {
        let facts = AudioStreamFacts(audioOn: .selfDevice, activeStrategy: "virtual_sink", outputDeviceName: "HDMI")
        let state = tvAudioHealthState(facts: facts, health: health(), requestedAudio: .auto, words: words)
        XCTAssertEqual(state.rows.map(\.id), ["status", "format", "device", "capture", "buffer", "burst", "underruns"])
        XCTAssertEqual(state.rows.map(\.label), [
            words.audioStatusLabel, words.audioFormatLabel, words.audioOutputDeviceLabel, words.soundCaptureLabel,
            words.audioBufferLabel, words.audioHardwareBurstLabel, words.audioUnderrunsLabel
        ])
    }

    // MARK: - Captured channels banner

    func testTheBannerAppearsWhenThePCCapturesFewerChannelsThanAsked() {
        func mismatch(_ facts: AudioStreamFacts, asked: StreamAudioPreset) -> String? {
            tvAudioHealthState(facts: facts, health: health(), requestedAudio: asked, words: words).mismatchText
        }
        let stereoCapture = AudioStreamFacts(channels: 2, capturedChannels: 2)
        XCTAssertEqual(mismatch(stereoCapture, asked: .surround51), words.audioCapturedStereoBanner("2.0", "5.1"))
        XCTAssertEqual(mismatch(stereoCapture, asked: .surround71), words.audioCapturedStereoBanner("2.0", "7.1"))
        XCTAssertNil(mismatch(stereoCapture, asked: .stereo), "what was asked for is what is captured")
        let surroundHardware = AudioStreamFacts(channels: 2, capturedChannels: 2, hardwareMaxOutputChannels: 6)
        XCTAssertEqual(
            mismatch(surroundHardware, asked: .auto),
            words.audioCapturedStereoBanner("2.0", "5.1"),
            "Auto asks for what the stream or the hardware can carry, whichever is more"
        )
        XCTAssertNil(mismatch(AudioStreamFacts(channels: 6), asked: .surround71), "a PC that reports no captured count is not judged")
        XCTAssertNil(mismatch(AudioStreamFacts(channels: 2, capturedChannels: 0), asked: .surround51))
        XCTAssertNil(mismatch(AudioStreamFacts(channels: 2, capturedChannels: 2, isMoonlight: true), asked: .surround51))
    }

    // MARK: - Drawer

    private func drawer(
        _ facts: AudioStreamFacts,
        current: StreamAudioPreset = .auto,
        draft: StreamAudioPreset = .auto,
        strategy: StreamSoundStrategyPreset = .auto
    ) -> TVAudioStreamDrawerState {
        var settings = StreamQuickSettings.defaults
        settings.audio = current
        return tvAudioStreamDrawerState(facts: facts, currentSettings: settings, draftAudio: draft, draftStrategy: strategy, words: words)
    }

    func testAStagedFormatWaitsForApplyAndAMutedStreamCountsAsAuto() {
        XCTAssertFalse(drawer(AudioStreamFacts(), current: .auto, draft: .auto).hasPendingApply)
        XCTAssertTrue(drawer(AudioStreamFacts(), current: .auto, draft: .surround51).hasPendingApply)
        XCTAssertFalse(drawer(AudioStreamFacts(), current: .mute, draft: .auto).hasPendingApply)
        XCTAssertTrue(drawer(AudioStreamFacts(), current: .mute, draft: .stereo).hasPendingApply)
    }

    func testTheRouteFollowsProtocolEightWhenThePCSpeaksItAndTheSoundsPlaceOtherwise() {
        let expected: [(StreamAudioRouteV8, PlayAudioRouteChoice, String)] = [
            (.withStream, .withScreen, words.audioRouteThisDeviceOnly),
            (.deviceOnly, .withScreen, words.audioRouteThisDeviceOnly),
            (.both, .both, words.audioRouteHereAndPc),
            (.pcOnly, .pcOnly, words.audioRoutePcSpeakersOnly),
            (.off, .off, words.off)
        ]
        for (wire, route, label) in expected {
            let state = drawer(AudioStreamFacts(audioOn: .none, audioRouteV8: wire))
            XCTAssertEqual(state.currentRoute, route, "\(wire)")
            XCTAssertEqual(state.routeValue, label, "\(wire)")
        }
        XCTAssertEqual(drawer(AudioStreamFacts(audioOn: .selfDevice)).currentRoute, .withScreen)
        XCTAssertEqual(drawer(AudioStreamFacts(audioOn: .otherDevice)).currentRoute, .off)
        XCTAssertEqual(drawer(AudioStreamFacts(audioOn: .none)).routeValue, words.off)
    }

    func testTheSourceIsThePCsOrTheSystemsWhenItNamesNone() {
        let expected: [(ScreenAudioSourceV8?, ScreenAudioSourceV8, String)] = [
            (nil, .systemDefault, words.audioSourceSystem),
            (.systemDefault, .systemDefault, words.audioSourceSystem),
            (.appProcess, .appProcess, words.audioSourceApp),
            (.excludeVoice, .excludeVoice, words.audioSourceExcludeVoice)
        ]
        for (reported, source, label) in expected {
            let state = drawer(AudioStreamFacts(audioSourceV8: reported))
            XCTAssertEqual(state.currentSource, source)
            XCTAssertEqual(state.audioSourceValue, label)
        }
    }

    func testTheFormatRowSaysWhatAutoResolvesToOnceTheOutputIsKnown() {
        let known = AudioStreamFacts(outputDeviceName: "HDMI", hardwareMaxOutputChannels: 8)
        XCTAssertEqual(drawer(known, draft: .auto).soundFormatValue, words.audioAutoOutputSummary("7.1", "HDMI"))
        XCTAssertEqual(
            drawer(known, draft: .surround51).soundFormatValue,
            StreamSettingsFormatting.audioLabel(.surround51, words: words),
            "a chosen format is named as it is"
        )
        XCTAssertEqual(
            drawer(AudioStreamFacts(), draft: .auto).soundFormatValue,
            StreamSettingsFormatting.audioLabel(.auto, words: words),
            "Auto with no output known is plain Auto"
        )
    }

    func testTheLocalMuteRowSaysMutedInTheWarningColour() {
        let muted = drawer(AudioStreamFacts(locallyMuted: true))
        XCTAssertEqual(muted.localMuteValue, words.audioMutedLocallyStatus)
        XCTAssertEqual(muted.localMuteColor, DishTheme.warning)
        let sounding = drawer(AudioStreamFacts())
        XCTAssertEqual(sounding.localMuteValue, words.soundOn)
        XCTAssertEqual(sounding.localMuteColor, DishTheme.onSurface)
    }

    func testASatelliteShowsItsRoutingRowsByWhatThePCCanDo() {
        let silent = drawer(AudioStreamFacts(hostSupportsSound: false, speaksProtocol8: true))
        XCTAssertFalse(silent.showSatelliteRouting)
        XCTAssertFalse(silent.showAudioSource)
        let legacy = drawer(AudioStreamFacts(hostSupportsSound: true, speaksProtocol8: false))
        XCTAssertTrue(legacy.showSatelliteRouting)
        XCTAssertFalse(legacy.showAudioSource, "choosing a source is protocol 8")
        let current = drawer(AudioStreamFacts(hostSupportsSound: true, speaksProtocol8: true, audioOn: .otherDevice))
        XCTAssertTrue(current.showSatelliteRouting)
        XCTAssertTrue(current.showAudioSource)
        XCTAssertTrue(current.showBringHere, "sound on another device can be brought here")
        XCTAssertFalse(drawer(AudioStreamFacts(hostSupportsSound: true, audioOn: .selfDevice)).showBringHere)
        XCTAssertTrue(current.showCaptureRow)
        XCTAssertFalse(current.showMoonlightNote)
    }

    func testAMoonlightHostShowsItsNoteAndNoneOfTheSatelliteRows() {
        let state = drawer(AudioStreamFacts(hostSupportsSound: true, speaksProtocol8: true, audioOn: .otherDevice, isMoonlight: true))
        XCTAssertTrue(state.showMoonlightNote)
        XCTAssertFalse(state.showSatelliteRouting)
        XCTAssertFalse(state.showAudioSource)
        XCTAssertFalse(state.showBringHere)
        XCTAssertFalse(state.showCaptureRow)
    }

    func testTheCaptureRowNamesTheStagedStrategyAndGreysOnceThePCLocksIt() {
        let free = drawer(AudioStreamFacts(), strategy: .virtualSink)
        XCTAssertEqual(free.captureValue, StreamSettingsFormatting.soundStrategyLabel(.virtualSink, words: words))
        XCTAssertEqual(free.captureColor, DishTheme.onSurface)
        XCTAssertFalse(free.captureLocked)
        let locked = drawer(AudioStreamFacts(strategyLockedByHost: true), strategy: .loopbackShared)
        XCTAssertEqual(locked.captureValue, StreamSettingsFormatting.soundStrategyLabel(.loopbackShared, words: words))
        XCTAssertEqual(locked.captureColor, DishTheme.disabled)
        XCTAssertTrue(locked.captureLocked)
    }
}
