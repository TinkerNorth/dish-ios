// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Trailing `380 pt` (`TVMetrics.drawerWidth`) slide-over `Audio stream` drawer
/// for Apple TV (`D-105`), isolating 2 Hz audio health reads into a leaf view
/// while exposing local mute, 1-tap reclaim when `audioOn == .otherDevice`,
/// stream route, sound format, and PC sound capture strategy.
package struct TVAudioStreamDrawer: View {
    let pcId: String
    let facts: AudioStreamFacts
    let currentSettings: StreamQuickSettings
    let onSetLocalMuted: @MainActor (Bool) -> Void
    let onSetRoute: @MainActor (PlayAudioRouteChoice) -> Void
    let onUpdateSettings: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    let onDismiss: @MainActor () -> Void

    private let words = L10n.app

    package var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            Text(words.audioStreamTitle)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    TVAudioHealthLeaf(pcId: pcId, facts: facts)
                    actionRows
                }
            }
            Button(words.done, action: onDismiss)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.audioStream.done")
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
        .accessibilityIdentifier("play.audioStreamDrawer")
    }

    @ViewBuilder private var actionRows: some View {
        if !facts.isMoonlight, facts.audioOn == .otherDevice {
            Button(words.bringSoundHereAction, action: bringSoundHere)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.audioStream.bringHere")
        }
        Button(action: toggleLocalMute) {
            HStack(spacing: DishSpace.s4) {
                Text(words.audioLocalMuteLabel)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                Spacer(minLength: DishSpace.s2)
                Text(facts.locallyMuted ? words.audioMutedLocallyStatus : words.soundOn)
                    .font(DishFont.subheadline.weight(.semibold))
                    .foregroundStyle(facts.locallyMuted ? DishTheme.warning : DishTheme.onSurface)
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityIdentifier("tv.audioStream.localMute")

        if !facts.isMoonlight, facts.hostSupportsSound {
            Button(action: toggleStreamRoute) {
                HStack(spacing: DishSpace.s4) {
                    Text(words.audioStreamRouteSection)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                    Spacer(minLength: DishSpace.s2)
                    Text(facts.audioOn == .selfDevice ? words.withTheScreen : words.soundOff)
                        .font(DishFont.subheadline.weight(.semibold))
                        .foregroundStyle(DishTheme.onSurface)
                }
            }
            .buttonStyle(TVRowButtonStyle())
            .accessibilityIdentifier("tv.audioStream.route")
        }

        Button(action: cycleSoundFormat) {
            HStack(spacing: DishSpace.s4) {
                Text(words.soundFormatLabel)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                Spacer(minLength: DishSpace.s2)
                Text(StreamSettingsFormatting.audioLabel(currentSettings.audio, words: words))
                    .font(DishFont.subheadline.weight(.semibold))
                    .foregroundStyle(DishTheme.onSurface)
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityIdentifier("tv.audioStream.format")

        if !facts.isMoonlight {
            Button(action: cycleSoundStrategy) {
                HStack(spacing: DishSpace.s4) {
                    Text(words.soundCaptureLabel)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                    Spacer(minLength: DishSpace.s2)
                    Text(StreamSettingsFormatting.soundStrategyLabel(currentSettings.soundStrategy, words: words))
                        .font(DishFont.subheadline.weight(.semibold))
                        .foregroundStyle(facts.strategyLockedByHost ? DishTheme.disabled : DishTheme.onSurface)
                }
            }
            .buttonStyle(TVRowButtonStyle())
            .disabled(facts.strategyLockedByHost)
            .accessibilityIdentifier("tv.audioStream.capture")
        }
    }

    private func bringSoundHere() {
        onSetRoute(.bringHere)
    }

    private func toggleLocalMute() {
        onSetLocalMuted(!facts.locallyMuted)
    }

    private func toggleStreamRoute() {
        onSetRoute(facts.audioOn == .selfDevice ? .off : .withScreen)
    }

    private func cycleSoundFormat() {
        let all = StreamAudioPreset.allCases
        let idx = all.firstIndex(of: currentSettings.audio) ?? 0
        let next = all[(idx + 1) % all.count]
        onUpdateSettings { $0.audio = next }
    }

    private func cycleSoundStrategy() {
        let all = StreamSoundStrategyPreset.allCases
        let idx = all.firstIndex(of: currentSettings.soundStrategy) ?? 0
        let next = all[(idx + 1) % all.count]
        onUpdateSettings { $0.soundStrategy = next }
    }
}

private struct TVAudioHealthLeaf: View {
    let pcId: String
    let facts: AudioStreamFacts

    @Environment(AppModel.self) private var model
    private let words = L10n.app

    var body: some View {
        let health = model.audioStreamHealth(for: pcId)
        let statusText: String = if facts.locallyMuted || health.locallyMuted {
            words.audioMutedLocallyStatus
        } else if !facts.isMoonlight, facts.audioOn == .otherDevice {
            words.onAnotherDevice
        } else if !facts.isMoonlight, facts.audioOn == .none {
            words.soundOff
        } else if health.isPlaying || health.bufferedFrames > 0 {
            words.audioPlayingStatus
        } else {
            words.audioWaitingStatus
        }
        let channels = max(facts.channels, health.channels)
        let layout = channels == 8 ? "7.1" : (channels == 6 ? "5.1" : "2.0")
        let bitratePart = facts.bitrateKbps.map { "\($0) kbps" }
        let formatText = ["Opus", "48 kHz", "5 ms", layout, bitratePart].compactMap(\.self).joined(separator: lineSeparator)
        let queued = String(format: "%.1f", locale: Locale.current, health.queuedMs)
        let target = String(format: "%.1f", locale: Locale.current, health.targetMs)
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            healthLine(words.audioStatusLabel, statusText)
            healthLine(words.audioFormatLabel, formatText)
            healthLine(words.audioBufferLabel, "\(queued) / \(target) ms")
            healthLine(words.audioUnderrunsLabel, "\(health.underrunFrames)")
        }
    }

    private func healthLine(_ label: String, _ value: String) -> some View {
        HStack(spacing: DishSpace.s3) {
            Text(label)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
            Spacer(minLength: DishSpace.s2)
            Text(value)
                .font(DishFont.monoDetail)
                .monospacedDigit()
                .foregroundStyle(DishTheme.onSurface)
                .lineLimit(1)
        }
    }
}
