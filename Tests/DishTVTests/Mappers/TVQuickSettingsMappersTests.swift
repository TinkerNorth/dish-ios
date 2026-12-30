// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import XCTest

/// The Apple TV Video stream drawer: what its rows say, which steps apply
/// live and which wait for Apply, and when its staged draft may follow the
/// settings the stream is running with.
final class TVQuickSettingsMappersTests: XCTestCase {

    private let words = L10n.app
    private let display = ScreenDisplayMetrics(widthPx: 3840, heightPx: 2160, maxFps: 120, maxEdrHeadroom: 2.0)

    private func state(
        current: StreamQuickSettings = .defaults,
        draft: StreamQuickSettings,
        isMoonlight: Bool = false,
        isDebouncePending: Bool = false
    ) -> TVQuickSettingsDrawerState {
        tvQuickSettingsDrawerState(
            current: current,
            draft: draft,
            display: display,
            isMoonlight: isMoonlight,
            isDebouncePending: isDebouncePending,
            words: words
        )
    }

    /// What the drawer's `onChange(of: current)` leaves in the draft.
    private func draft(
        _ draft: StreamQuickSettings,
        after current: StreamQuickSettings,
        isDebouncePending: Bool
    ) -> StreamQuickSettings {
        state(current: current, draft: draft, isDebouncePending: isDebouncePending).draftFollowsCurrent ? current : draft
    }

    // MARK: - Pending changes

    func testAnUnchangedDraftHasNothingToApplyAndFollowsCurrent() {
        let unchanged = state(draft: .defaults)
        XCTAssertFalse(unchanged.hasPendingApply)
        XCTAssertFalse(unchanged.isFastPath1Eligible)
        XCTAssertTrue(unchanged.draftFollowsCurrent)
        XCTAssertFalse(unchanged.canResetVideoToAuto)
    }

    func testABitrateOrPacingStepOnASatelliteAppliesLive() {
        var bitrate = StreamQuickSettings.defaults
        bitrate.bitrate = .mbps50
        var pacing = StreamQuickSettings.defaults
        pacing.pacingMode = .smooth
        for stepped in [bitrate, pacing] {
            let live = state(draft: stepped)
            XCTAssertTrue(live.isFastPath1Eligible)
            XCTAssertFalse(live.hasPendingApply)
            XCTAssertTrue(live.canResetVideoToAuto)
        }
    }

    func testAStepThatRestartsTheEncoderOnASatelliteWaitsForApply() {
        var resolution = StreamQuickSettings.defaults
        resolution.resolution = .p1080
        var codec = StreamQuickSettings.defaults
        codec.codec = .h264
        for stepped in [resolution, codec] {
            let staged = state(draft: stepped)
            XCTAssertTrue(staged.hasPendingApply)
            XCTAssertFalse(staged.isFastPath1Eligible)
            XCTAssertFalse(staged.draftFollowsCurrent, "a draft that waits for Apply keeps its staged values")
        }
    }

    /// Frame pacing never reaches a Moonlight host, and the drawer still
    /// stages it: nothing on Moonlight applies while the user steps.
    func testEveryVideoStepOnMoonlightWaitsForApply() {
        var bitrate = StreamQuickSettings.defaults
        bitrate.bitrate = .mbps50
        var pacing = StreamQuickSettings.defaults
        pacing.pacingMode = .smooth
        XCTAssertEqual(StreamReconfigureFastPath.classify(from: .defaults, to: pacing, isSatellite: false), .none)
        for stepped in [bitrate, pacing] {
            let staged = state(draft: stepped, isMoonlight: true)
            XCTAssertTrue(staged.hasPendingApply)
            XCTAssertFalse(staged.isFastPath1Eligible)
            XCTAssertFalse(staged.draftFollowsCurrent)
        }
    }

    func testADifferenceOutsideTheVideoSettingsIsNotAStagedChange() {
        var stepped = StreamQuickSettings.defaults
        stepped.audio = .surround51
        for isMoonlight in [false, true] {
            let untouched = state(draft: stepped, isMoonlight: isMoonlight)
            XCTAssertFalse(untouched.hasPendingApply)
            XCTAssertFalse(untouched.isFastPath1Eligible)
            XCTAssertTrue(untouched.draftFollowsCurrent)
        }
    }

    // MARK: - The draft and the running settings

    func testTheDraftKeepsItsStepWhileTheEnginesDebounceIsPending() {
        var stepped = StreamQuickSettings.defaults
        stepped.bitrate = .mbps50
        XCTAssertFalse(state(draft: stepped, isDebouncePending: true).draftFollowsCurrent)
        XCTAssertTrue(state(draft: stepped, isDebouncePending: false).draftFollowsCurrent)
    }

    /// Step Bitrate, let the engine apply it, reset the video to default, then
    /// step another knob: the reset bitrate must not travel back to the engine.
    func testAResetAfterAnAppliedStepIsNotUndoneByTheNextStep() {
        let inherited = StreamQuickSettings.defaults
        var current = inherited
        var staged = inherited

        staged.bitrate = .mbps50
        XCTAssertEqual(draft(staged, after: current, isDebouncePending: true), staged)

        current.videoSettings = staged.videoSettings
        staged = draft(staged, after: current, isDebouncePending: false)
        XCTAssertEqual(staged, current)

        current = inherited
        staged = draft(staged, after: current, isDebouncePending: false)
        XCTAssertEqual(staged.bitrate, inherited.bitrate, "the drawer shows the bitrate the stream went back to")
        XCTAssertFalse(state(current: current, draft: staged).canResetVideoToAuto)

        staged.pacingMode = .smooth
        var sent = current
        sent.videoSettings = staged.videoSettings
        XCTAssertEqual(sent.bitrate, inherited.bitrate)
        XCTAssertEqual(sent.pacingMode, .smooth)
    }

    // MARK: - Rows

    func testTheRowsWordTheDraft() {
        var stepped = StreamQuickSettings.defaults
        stepped.resolution = .p1440
        stepped.frameRate = .fps120
        stepped.hdr = .on
        stepped.bitrate = .mbps80
        stepped.pacingMode = .lowestLatency
        stepped.codec = .hevc
        stepped.color = .yuv444
        stepped.displayStrategy = .virtual
        stepped.sessionMode = .desktop
        let rows = state(draft: stepped)
        XCTAssertEqual(rows.autoSummary, StreamSettingsFormatting.resolvedAutoSummary(display: display, words: words))
        XCTAssertEqual(rows.resolutionValue, "1440p")
        XCTAssertEqual(rows.frameRateValue, words.hertz(120))
        XCTAssertEqual(rows.hdrValue, words.onHdr10)
        XCTAssertEqual(rows.bitrateValue, words.telemetryMbps("80"))
        XCTAssertEqual(rows.pacingValue, words.lowestLatency)
        XCTAssertEqual(rows.codecValue, "HEVC")
        XCTAssertEqual(rows.colorValue, "4:4:4")
        XCTAssertEqual(rows.displayStrategyValue, words.virtualDisplay)
        XCTAssertEqual(rows.sessionModeValue, words.desktopApp)
        XCTAssertEqual(rows.bitrateExplanation, words.bitrateTier80Explanation)
    }

    func testAnExplicitBitrateIsWordedInPlaceOfThePreset() {
        var explicit = StreamQuickSettings.defaults
        explicit.bitrate = .mbps50
        explicit.bitrateMbps = 20
        XCTAssertEqual(state(draft: explicit).bitrateValue, words.telemetryMbps("20"))
        XCTAssertEqual(state(draft: explicit).bitrateExplanation, words.bitrateTier50Explanation)
    }

    func testABitrateSavedOutsideTheStopsKeepsItsOwnWords() {
        var saved = StreamQuickSettings.defaults
        saved.bitrate = .mbps50
        saved.bitrateMbps = 65
        XCTAssertEqual(state(draft: saved).bitrateValue, words.bitrateSavedLabel(65))
        XCTAssertEqual(state(draft: saved).bitrateExplanation, words.bitrateSavedLabel(65))
    }

    func testTheAutoBitrateEstimateFollowsTheDisplayUntilTheDraftNamesASize() {
        let fromDisplay = SatelliteAutoBitrateRange.estimate(width: 3840, height: 2160, fps: 120, hdr10: true)
        XCTAssertEqual(
            state(draft: .defaults).bitrateExplanation,
            paragraph(
                words.bitrateTierAutoExplanation,
                words.bitrateAutoEstimate(fromDisplay.startMbps, fromDisplay.floorMbps, fromDisplay.ceilingMbps)
            )
        )

        var named = StreamQuickSettings.defaults
        named.resolution = .p1080
        named.frameRate = .fps60
        named.hdr = .off
        let fromDraft = SatelliteAutoBitrateRange.estimate(width: 1920, height: 1080, fps: 60, hdr10: false)
        XCTAssertNotEqual(fromDraft, fromDisplay)
        XCTAssertEqual(
            state(draft: named).bitrateExplanation,
            paragraph(
                words.bitrateTierAutoExplanation,
                words.bitrateAutoEstimate(fromDraft.startMbps, fromDraft.floorMbps, fromDraft.ceilingMbps)
            )
        )
    }

    func testOnAnSdrDisplayOnlyHdrOnCountsTowardsTheEstimate() {
        let sdr = ScreenDisplayMetrics(widthPx: 1920, heightPx: 1080, maxFps: 60)
        var forced = StreamQuickSettings.defaults
        forced.hdr = .on
        for (settings, hdr10) in [(StreamQuickSettings.defaults, false), (forced, true)] {
            let range = SatelliteAutoBitrateRange.estimate(width: 1920, height: 1080, fps: 60, hdr10: hdr10)
            let explanation = tvQuickSettingsDrawerState(
                current: .defaults,
                draft: settings,
                display: sdr,
                isMoonlight: false,
                isDebouncePending: false,
                words: words
            ).bitrateExplanation
            XCTAssertEqual(
                explanation,
                paragraph(
                    words.bitrateTierAutoExplanation,
                    words.bitrateAutoEstimate(range.startMbps, range.floorMbps, range.ceilingMbps)
                )
            )
        }
    }

    func testMoonlightGetsNoSatelliteEstimate() {
        XCTAssertEqual(state(draft: .defaults, isMoonlight: true).bitrateExplanation, words.bitrateTierAutoExplanation)
    }

    func testTheGuideListsEveryBitrateTier() {
        let guide = state(draft: .defaults).guideLines
        XCTAssertEqual(guide.count, StreamBitratePreset.allCases.count)
        XCTAssertEqual(guide.first, "\(words.moonlightAuto): \(words.bitrateTierAutoExplanation)")
        XCTAssertEqual(guide.last, "\(words.telemetryMbps("250")): \(words.bitrateTier250Explanation)")
    }

    // MARK: - Capability gate

    func testTheHostsGateIsUsedAndTheDisplaysIsTheFallback() {
        let host = StreamCapabilityGate(
            supportsAv1: false,
            supportsHevc: true,
            supportsHdr10: false,
            supportsChroma444: false,
            maxRefreshHz: 90
        )
        XCTAssertEqual(tvQuickSettingsCapabilityGate(capabilities: host, display: display), host)
        XCTAssertEqual(
            tvQuickSettingsCapabilityGate(capabilities: nil, display: display),
            StreamCapabilityGate.resolve(display: display)
        )
    }
}
