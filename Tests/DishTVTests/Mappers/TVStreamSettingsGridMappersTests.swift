// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishTV
import XCTest

/// What Select does to each knob of the Apple TV's stream settings grid.
final class TVStreamSettingsGridMappersTests: XCTestCase {

    private let everything = StreamCapabilityGate(
        supportsAv1: true,
        supportsHevc: true,
        supportsHdr10: true,
        supportsChroma444: true,
        maxRefreshHz: 240
    )
    private let plain = StreamCapabilityGate(
        supportsAv1: false,
        supportsHevc: false,
        supportsHdr10: false,
        supportsChroma444: false,
        maxRefreshHz: 60
    )

    private func stepped(
        _ knob: StreamSettingKnob,
        _ settings: StreamQuickSettings,
        gate: StreamCapabilityGate? = nil
    ) -> StreamQuickSettings {
        var next = settings
        tvStreamSettingStep(knob, from: settings, gate: gate ?? everything)(&next)
        return next
    }

    /// Selects a knob once per option and reads what it stood at each time.
    private func walk<T: Equatable>(
        _ knob: StreamSettingKnob,
        _ value: KeyPath<StreamQuickSettings, T>,
        count: Int,
        gate: StreamCapabilityGate? = nil
    ) -> [T] {
        var settings = StreamQuickSettings.defaults
        return (0 ..< count).map { _ in
            settings = stepped(knob, settings, gate: gate)
            return settings[keyPath: value]
        }
    }

    /// Every option once, in the order of `options` from the one after
    /// `start`, and back at `start`.
    private func inOrder<T: Equatable>(_ options: [T], from start: T) throws -> [T] {
        let index = try XCTUnwrap(options.firstIndex(of: start))
        return Array(options[(index + 1)...] + options[...index])
    }

    func testSelectWalksEveryOptionOfAKnobAndComesBackToTheFirst() throws {
        let start = StreamQuickSettings.defaults
        XCTAssertEqual(
            walk(.resolution, \.resolution, count: StreamResolutionPreset.allCases.count),
            try inOrder(StreamResolutionPreset.allCases, from: start.resolution)
        )
        XCTAssertEqual(
            walk(.pacingMode, \.pacingMode, count: StreamPacingMode.allCases.count),
            try inOrder(StreamPacingMode.allCases, from: start.pacingMode)
        )
        XCTAssertEqual(
            walk(.soundStrategy, \.soundStrategy, count: StreamSoundStrategyPreset.allCases.count),
            try inOrder(StreamSoundStrategyPreset.allCases, from: start.soundStrategy)
        )
        XCTAssertEqual(
            walk(.displayStrategy, \.displayStrategy, count: StreamDisplayStrategyPreset.allCases.count),
            try inOrder(StreamDisplayStrategyPreset.allCases, from: start.displayStrategy)
        )
        XCTAssertEqual(
            walk(.sessionMode, \.sessionMode, count: StreamSessionModePreset.allCases.count),
            try inOrder(StreamSessionModePreset.allCases, from: start.sessionMode)
        )
        XCTAssertEqual(
            walk(.audio, \.audio, count: StreamAudioPreset.selectableCases.count),
            try inOrder(StreamAudioPreset.selectableCases, from: start.audio)
        )
    }

    func testAKnobOffersOnlyWhatTheDeviceCanShow() throws {
        for gate in [everything, plain] {
            let start = StreamQuickSettings.defaults
            XCTAssertEqual(
                walk(.frameRate, \.frameRate, count: gate.allowedFrameRates.count, gate: gate),
                try inOrder(gate.allowedFrameRates, from: start.frameRate)
            )
            XCTAssertEqual(
                walk(.hdr, \.hdr, count: gate.allowedHdrModes.count, gate: gate),
                try inOrder(gate.allowedHdrModes, from: start.hdr)
            )
            XCTAssertEqual(
                walk(.codec, \.codec, count: gate.allowedCodecs.count, gate: gate),
                try inOrder(gate.allowedCodecs, from: start.codec)
            )
            XCTAssertEqual(
                walk(.color, \.color, count: gate.allowedColorModes.count, gate: gate),
                try inOrder(gate.allowedColorModes, from: start.color)
            )
        }
    }

    func testAValueTheDeviceDoesNotOfferStepsToTheFirstOption() {
        var settings = StreamQuickSettings.defaults
        settings.codec = .av1
        settings.hdr = .on
        settings.color = .yuv444
        settings.frameRate = .fps120
        XCTAssertEqual(stepped(.codec, settings, gate: plain).codec, .auto)
        XCTAssertEqual(stepped(.hdr, settings, gate: plain).hdr, .auto)
        XCTAssertEqual(stepped(.color, settings, gate: plain).color, .yuv420)
        XCTAssertEqual(stepped(.frameRate, settings, gate: plain).frameRate, .auto)
    }

    func testABitrateStepReplacesTheManualCap() {
        var settings = StreamQuickSettings.defaults
        settings.bitrateMbps = 123
        for _ in StreamBitratePreset.allCases {
            settings = stepped(.bitrate, settings)
            XCTAssertEqual(settings.bitrateMbps, settings.bitrate.mbps)
        }
        XCTAssertEqual(settings.bitrate, StreamQuickSettings.defaults.bitrate, "once round every preset")
    }

    func testTheRetiredMuteStepsAsAutoDoes() {
        var muted = StreamQuickSettings.defaults
        muted.audio = .mute
        XCTAssertEqual(stepped(.audio, muted).audio, stepped(.audio, .defaults).audio)
    }

    func testAStepChangesItsOwnKnobOnly() {
        for knob in StreamSettingKnob.allCases {
            let sparse = SparseStreamSettings.diff(from: .defaults, to: stepped(knob, .defaults))
            XCTAssertEqual(StreamSettingKnob.allCases.filter(sparse.isCustomized), [knob], "\(knob)")
        }
    }
}
