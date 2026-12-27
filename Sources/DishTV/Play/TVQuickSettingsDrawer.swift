// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Trailing `380 pt` (`DishLayout.tvDrawerWidth`) slide-over 10-knob Stream
/// Quick Settings drawer over live video (`D-97`, `D-101`, `D-103`):
/// - All 10 knobs (`Resolution`, `Frame rate` up to `240 Hz`, `HDR`, `Bitrate`
///   `5..250 Mbps`, `Frame pacing`, `Codec` incl. `PyroWave`, `Color`, `Sound`,
///   `Display strategy`, `Session mode`)
/// - Live resolved display summary (`Auto (3840×2160 · 60 Hz · HDR10)`)
/// - Transient `This session` scope with one-click `Save for this game` and
///   `Save for this PC` promotion actions, plus `Reset to default`.
package struct TVQuickSettingsDrawer: View {
    let current: StreamQuickSettings
    var display = ScreenDisplayMetrics()
    var hasLiveOverrides = false
    var canSaveForGame = false
    let onUpdate: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    let onReset: @MainActor () -> Void
    var onSaveForGame: (@MainActor () -> Void)?
    var onSaveForPc: (@MainActor () -> Void)?
    let onDismiss: @MainActor () -> Void

    private let words = L10n.app

    package var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    knobRows
                    sessionActions
                }
            }
            Button(words.done, action: onDismiss)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.quickSettings.done")
        }
        .padding(DishSpace.s8)
        .frame(width: TVMetrics.drawerWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
        )
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.quickSettingsDrawer")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(words.streamQualityTitle)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Text(StreamSettingsFormatting.resolvedAutoSummary(display: display, words: words))
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
                .lineLimit(2)
        }
    }

    @ViewBuilder private var knobRows: some View {
        cycleRow(
            id: "tv.quickSettings.resolution",
            label: words.resolutionLabel,
            value: StreamSettingsFormatting.resolutionLabel(current.resolution, words: words),
            action: cycleResolution
        )
        cycleRow(
            id: "tv.quickSettings.frameRate",
            label: words.frameRateLabel,
            value: StreamSettingsFormatting.frameRateLabel(current.frameRate, words: words),
            action: cycleFrameRate
        )
        cycleRow(
            id: "tv.quickSettings.hdr",
            label: words.hdrLabel,
            value: StreamSettingsFormatting.hdrLabel(current.hdr, words: words),
            action: cycleHdr
        )
        cycleRow(
            id: "tv.quickSettings.bitrate",
            label: words.bitrateLabel,
            value: StreamSettingsFormatting.bitrateLabel(current.bitrate, explicitMbps: current.bitrateMbps, words: words),
            action: cycleBitrate
        )
        cycleRow(
            id: "tv.quickSettings.pacing",
            label: words.framePacingLabel,
            value: StreamSettingsFormatting.pacingLabel(current.pacingMode, words: words),
            action: cyclePacing
        )
        cycleRow(
            id: "tv.quickSettings.codec",
            label: words.codecLabel,
            value: StreamSettingsFormatting.codecLabel(current.codec, words: words),
            action: cycleCodec
        )
        cycleRow(
            id: "tv.quickSettings.color",
            label: words.colorLabel,
            value: StreamSettingsFormatting.colorLabel(current.color),
            action: cycleColor
        )
        cycleRow(
            id: "tv.quickSettings.audio",
            label: words.soundFormatLabel,
            value: StreamSettingsFormatting.audioLabel(current.audio, words: words),
            action: cycleAudio
        )
        cycleRow(
            id: "tv.quickSettings.displayStrategy",
            label: words.displayStrategyLabel,
            value: StreamSettingsFormatting.displayStrategyLabel(current.displayStrategy, words: words),
            action: cycleDisplayStrategy
        )
        cycleRow(
            id: "tv.quickSettings.sessionMode",
            label: words.sessionModeLabel,
            value: StreamSettingsFormatting.sessionModeLabel(current.sessionMode, words: words),
            action: cycleSessionMode
        )
    }

    @ViewBuilder private var sessionActions: some View {
        if hasLiveOverrides {
            Text(words.thisSessionScope)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
                .padding(.top, DishSpace.s2)
            if canSaveForGame, let onSaveForGame {
                Button(words.saveForThisGame, action: onSaveForGame)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                    .accessibilityIdentifier("tv.quickSettings.saveForGame")
            }
            if let onSaveForPc {
                Button(words.saveForThisPc, action: onSaveForPc)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                    .accessibilityIdentifier("tv.quickSettings.saveForPc")
            }
            Button(words.resetToDefault, action: onReset)
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                .accessibilityIdentifier("tv.quickSettings.reset")
        } else if current != .defaults {
            Button(words.resetToAuto, action: onReset)
                .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                .accessibilityIdentifier("tv.quickSettings.reset")
        }
    }

    private func cycleRow(id: String, label: String, value: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DishSpace.s4) {
                Text(label)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                Spacer(minLength: DishSpace.s2)
                Text(value)
                    .font(DishFont.subheadline.weight(.semibold))
                    .foregroundStyle(DishTheme.onSurface)
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityIdentifier(id)
    }

    private func cycleResolution() {
        let next = nextCase(after: current.resolution, in: StreamResolutionPreset.allCases)
        onUpdate { $0.resolution = next }
    }

    private func cycleFrameRate() {
        let next = nextCase(after: current.frameRate, in: StreamFrameRatePreset.allCases)
        onUpdate { $0.frameRate = next }
    }

    private func cycleHdr() {
        let next = nextCase(after: current.hdr, in: StreamHdrPreset.allCases)
        onUpdate { $0.hdr = next }
    }

    private func cycleBitrate() {
        let next = nextCase(after: current.bitrate, in: StreamBitratePreset.allCases)
        onUpdate {
            $0.bitrate = next
            $0.bitrateMbps = next.mbps
        }
    }

    private func cyclePacing() {
        let next = nextCase(after: current.pacingMode, in: StreamPacingMode.allCases)
        onUpdate { $0.pacingMode = next }
    }

    private func cycleCodec() {
        let next = nextCase(after: current.codec, in: StreamCodecPreset.allCases)
        onUpdate { $0.codec = next }
    }

    private func cycleColor() {
        let next = nextCase(after: current.color, in: StreamColorPreset.allCases)
        onUpdate { $0.color = next }
    }

    private func cycleAudio() {
        let next = nextCase(after: current.audio, in: StreamAudioPreset.allCases)
        onUpdate { $0.audio = next }
    }

    private func cycleDisplayStrategy() {
        let next = nextCase(after: current.displayStrategy, in: StreamDisplayStrategyPreset.allCases)
        onUpdate { $0.displayStrategy = next }
    }

    private func cycleSessionMode() {
        let next = nextCase(after: current.sessionMode, in: StreamSessionModePreset.allCases)
        onUpdate { $0.sessionMode = next }
    }

    private func nextCase<T: Equatable>(after current: T, in all: [T]) -> T {
        guard let idx = all.firstIndex(of: current), !all.isEmpty else { return current }
        return all[(idx + 1) % all.count]
    }
}
