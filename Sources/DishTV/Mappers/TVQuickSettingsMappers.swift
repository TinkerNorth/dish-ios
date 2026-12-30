// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI

/// Pure derived view state & step logic for `TVQuickSettingsDrawer`.
package struct TVQuickSettingsDrawerState {
    package let autoSummary: String
    package let resolutionValue: String
    package let frameRateValue: String
    package let hdrValue: String
    package let bitrateValue: String
    package let pacingValue: String
    package let codecValue: String
    package let colorValue: String
    package let displayStrategyValue: String
    package let sessionModeValue: String
    package let bitrateExplanation: String
    package let guideLines: [String]
    package let hasPendingApply: Bool
    package let isFastPath1Eligible: Bool
    package let draftFollowsCurrent: Bool
    package let canResetVideoToAuto: Bool
}

package func tvQuickSettingsDrawerState(
    current: StreamQuickSettings,
    draft: StreamQuickSettings,
    display: ScreenDisplayMetrics,
    isMoonlight: Bool,
    isDebouncePending: Bool,
    words: L10n = .app
) -> TVQuickSettingsDrawerState {
    let dim = draft.resolution.dimensions ?? (display.widthPx, display.heightPx)
    let fps = draft.frameRate.fps ?? display.maxFps
    let hdrOn = draft.hdr == .on || (draft.hdr == .auto && display.supportsHdr10Display)
    let autoRange = SatelliteAutoBitrateRange.estimate(width: dim.0, height: dim.1, fps: fps, hdr10: hdrOn)
    let hasChanged = draft.videoSettings != current.videoSettings
    let fastPath = StreamReconfigureFastPath.classify(from: current, to: draft, isSatellite: !isMoonlight)
    let hasPendingApply = hasChanged && (isMoonlight || fastPath == .fastPath2 || fastPath == .fastPath3)
    let isFastPath1 = hasChanged && !isMoonlight && fastPath == .fastPath1
    let guideLines = StreamSettingsFormatting.bitrateGuideTiers(words: words).map { "\($0.label): \($0.detail)" }
    return TVQuickSettingsDrawerState(
        autoSummary: StreamSettingsFormatting.resolvedAutoSummary(display: display, words: words),
        resolutionValue: StreamSettingsFormatting.resolutionLabel(draft.resolution, words: words),
        frameRateValue: StreamSettingsFormatting.frameRateLabel(draft.frameRate, words: words),
        hdrValue: StreamSettingsFormatting.hdrLabel(draft.hdr, words: words),
        bitrateValue: StreamSettingsFormatting.bitrateLabel(draft.bitrate, explicitMbps: draft.bitrateMbps, words: words),
        pacingValue: StreamSettingsFormatting.pacingLabel(draft.pacingMode, words: words),
        codecValue: StreamSettingsFormatting.codecLabel(draft.codec, words: words),
        colorValue: StreamSettingsFormatting.colorLabel(draft.color),
        displayStrategyValue: StreamSettingsFormatting.displayStrategyLabel(draft.displayStrategy, words: words),
        sessionModeValue: StreamSettingsFormatting.sessionModeLabel(draft.sessionMode, words: words),
        bitrateExplanation: StreamSettingsFormatting.bitrateExplanation(
            preset: draft.bitrate,
            explicitMbps: draft.bitrateMbps,
            isSatellite: !isMoonlight,
            autoRange: autoRange,
            words: words
        ),
        guideLines: guideLines,
        hasPendingApply: hasPendingApply,
        isFastPath1Eligible: isFastPath1,
        draftFollowsCurrent: !hasPendingApply && !isDebouncePending,
        canResetVideoToAuto: draft.videoSettings != StreamQuickSettings.defaults.videoSettings
    )
}

package func tvQuickSettingsCapabilityGate(
    capabilities: StreamCapabilityGate?,
    display: ScreenDisplayMetrics
) -> StreamCapabilityGate {
    capabilities ?? StreamCapabilityGate.resolve(display: display)
}
