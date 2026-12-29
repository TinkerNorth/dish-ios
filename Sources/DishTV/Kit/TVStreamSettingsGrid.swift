// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Reusable 10-foot stream settings grid split cleanly into **Video** (with
/// 11-stop Bitrate Guide) and **Audio** (`Sound format` + `PC sound capture`)
/// across Apple TV Global `TVSettingsView`, Per-PC `TVConnectionDetailView`,
/// and Per-Game `TVGameDetailView` (`D-103`, `D-110`).
package struct TVStreamSettingsGrid: View {
    let current: StreamQuickSettings
    let display: ScreenDisplayMetrics
    var capabilities: StreamCapabilityGate?
    var sparseOverrides: SparseStreamSettings?
    var inherited: StreamQuickSettings?
    var isMoonlight = false
    let onUpdate: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    let onReset: @MainActor () -> Void

    @State private var showBitrateGuide = false

    private let words = L10n.app
    private let columns = Array(repeating: GridItem(.flexible(), spacing: DishSpace.s5), count: 2)

    private var gate: StreamCapabilityGate {
        capabilities ?? StreamCapabilityGate.resolve(display: display)
    }

    private var canReset: Bool {
        if let sparseOverrides {
            return !sparseOverrides.isEmpty
        }
        return current != .defaults
    }

    private var resetLabel: String {
        sparseOverrides != nil ? words.resetToDefault : words.resetToAuto
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            Text(StreamSettingsFormatting.resolvedAutoSummary(display: display, words: words))
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
            Text(words.videoSectionTitle)
                .font(DishFont.eyebrow)
                .foregroundStyle(DishTheme.muted)
            LazyVGrid(columns: columns, spacing: DishSpace.s4) {
                knobButton(.resolution, label: words.resolutionLabel, action: cycleResolution)
                knobButton(.frameRate, label: words.frameRateLabel, action: cycleFrameRate)
                knobButton(.hdr, label: words.hdrLabel, action: cycleHdr)
                knobButton(.bitrate, label: words.bitrateLabel, action: cycleBitrate)
                knobButton(.pacingMode, label: words.framePacingLabel, action: cyclePacing)
                knobButton(.codec, label: words.codecLabel, action: cycleCodec)
                knobButton(.color, label: words.colorLabel, action: cycleColor)
                knobButton(.displayStrategy, label: words.displayStrategyLabel, action: cycleDisplayStrategy)
                if !isMoonlight {
                    knobButton(.sessionMode, label: words.sessionModeLabel, action: cycleSessionMode)
                }
            }
            bitrateGuideSection
            Text(words.audioSectionTitle)
                .font(DishFont.eyebrow)
                .foregroundStyle(DishTheme.muted)
            LazyVGrid(columns: columns, spacing: DishSpace.s4) {
                knobButton(.audio, label: words.soundFormatLabel, action: cycleAudio)
                if !isMoonlight {
                    knobButton(.soundStrategy, label: words.soundCaptureLabel, action: cycleSoundStrategy)
                }
            }
            if canReset {
                Button(resetLabel, action: onReset)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
            }
        }
        .focusSection()
    }

    private var bitrateGuideSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            Button(words.bitrateGuideTitle) { showBitrateGuide.toggle() }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            if showBitrateGuide {
                ForEach(StreamSettingsFormatting.bitrateGuideTiers(words: words)) { row in
                    let line = "\(row.label): \(row.detail)"
                    Text(line)
                        .font(DishFont.caption)
                        .foregroundStyle(DishTheme.muted)
                }
            }
        }
    }

    private func knobButton(
        _ knob: StreamSettingKnob,
        label: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        let valueText = StreamSettingsFormatting.valueLabel(for: knob, in: current, words: words)
        let badge = badgeText(for: knob)
        return Button(action: action) {
            HStack(spacing: DishSpace.s4) {
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(label)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                    if let badge {
                        Text(badge.text)
                            .font(DishFont.caption)
                            .foregroundStyle(badge.tint)
                    }
                }
                Spacer(minLength: DishSpace.s2)
                Text(valueText)
                    .font(DishFont.subheadline.weight(.semibold))
                    .foregroundStyle(DishTheme.onSurface)
            }
        }
        .buttonStyle(TVRowButtonStyle())
    }

    private func badgeText(for knob: StreamSettingKnob) -> (text: String, tint: Color)? {
        guard let sparseOverrides else { return nil }
        if sparseOverrides.isCustomized(knob) {
            return (words.customBadge, DishTheme.primary)
        }
        let base = inherited ?? .defaults
        let inheritedText = StreamSettingsFormatting.valueLabel(for: knob, in: base, words: words)
        return (words.defaultWithInherited(inheritedText), DishTheme.muted)
    }

    private func cycleResolution() {
        let next = nextCase(after: current.resolution, in: StreamResolutionPreset.allCases)
        onUpdate { $0.resolution = next }
    }

    private func cycleFrameRate() {
        let next = nextCase(after: current.frameRate, in: gate.allowedFrameRates)
        onUpdate { $0.frameRate = next }
    }

    private func cycleHdr() {
        let next = nextCase(after: current.hdr, in: gate.allowedHdrModes)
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
        let next = nextCase(after: current.codec, in: gate.allowedCodecs)
        onUpdate { $0.codec = next }
    }

    private func cycleColor() {
        let next = nextCase(after: current.color, in: gate.allowedColorModes)
        onUpdate { $0.color = next }
    }

    private func cycleAudio() {
        let currentAudio = current.audio == .mute ? .auto : current.audio
        let next = nextCase(after: currentAudio, in: StreamAudioPreset.selectableCases)
        onUpdate { $0.audio = next }
    }

    private func cycleSoundStrategy() {
        let next = nextCase(after: current.soundStrategy, in: StreamSoundStrategyPreset.allCases)
        onUpdate { $0.soundStrategy = next }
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
        guard !all.isEmpty else { return current }
        guard let idx = all.firstIndex(of: current) else { return all[0] }
        return all[(idx + 1) % all.count]
    }
}
