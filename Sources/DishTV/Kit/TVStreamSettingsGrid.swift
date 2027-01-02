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
                knobButton(.resolution, label: words.resolutionLabel)
                knobButton(.frameRate, label: words.frameRateLabel)
                knobButton(.hdr, label: words.hdrLabel)
                knobButton(.bitrate, label: words.bitrateLabel)
                knobButton(.pacingMode, label: words.framePacingLabel)
                knobButton(.codec, label: words.codecLabel)
                knobButton(.color, label: words.colorLabel)
                knobButton(.displayStrategy, label: words.displayStrategyLabel)
                if !isMoonlight {
                    knobButton(.sessionMode, label: words.sessionModeLabel)
                }
            }
            bitrateGuideSection
            Text(words.audioSectionTitle)
                .font(DishFont.eyebrow)
                .foregroundStyle(DishTheme.muted)
            LazyVGrid(columns: columns, spacing: DishSpace.s4) {
                knobButton(.audio, label: words.soundFormatLabel)
                if !isMoonlight {
                    knobButton(.soundStrategy, label: words.soundCaptureLabel)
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

    private func knobButton(_ knob: StreamSettingKnob, label: String) -> some View {
        let valueText = StreamSettingsFormatting.valueLabel(for: knob, in: current, words: words)
        let badge = badgeText(for: knob)
        return Button { onUpdate(tvStreamSettingStep(knob, from: current, gate: gate)) } label: {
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
}
