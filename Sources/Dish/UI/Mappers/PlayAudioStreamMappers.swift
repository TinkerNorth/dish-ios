// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// One live 2 Hz readout row in the `Audio stream` sheet / tvOS drawer.
struct AudioHealthFactRow: Equatable, Identifiable {
    let id: String
    let label: String
    let value: String
    let valueColor: Color

    init(id: String, label: String, value: String, valueColor: Color = DishTheme.onSurface) {
        self.id = id
        self.label = label
        self.value = value
        self.valueColor = valueColor
    }
}

/// Complete declarative state for `PlayAudioStreamSheet`.
struct PlayAudioStreamSheetState: Equatable {
    let title: String
    let doneTitle: String
    let healthSectionTitle: String
    let routeSectionTitle: String
    let outputSectionTitle: String
    let localMuteLabel: String
    let localMuteHint: String
    let locallyMuted: Bool
    let isSatellite: Bool
    let hostSupportsSound: Bool
    let audioOnOtherDevice: Bool
    let bringSoundHereTitle: String
    let withScreenTitle: String
    let soundOffTitle: String
    let selectedRoute: PlayAudioRouteChoice
    let soundFormatLabel: String
    let soundFormatOptions: [QuickSettingOption<StreamAudioPreset>]
    let soundCaptureLabel: String
    let soundCaptureOptions: [QuickSettingOption<StreamSoundStrategyPreset>]
    let soundCaptureLocked: Bool
    let soundCaptureLockedNote: String?
    let canSaveSession: Bool
    let saveForGameTitle: String?
    let saveForPcTitle: String?
    let resetTitle: String?
    let currentSettings: StreamQuickSettings
}

func playAudioStreamSheetState(
    facts: AudioStreamFacts,
    settings: StreamQuickSettings,
    hasLiveOverrides: Bool,
    canSaveForGame: Bool,
    words: L10n = .app
) -> PlayAudioStreamSheetState {
    let isSatellite = !facts.isMoonlight
    let selectedRoute: PlayAudioRouteChoice = switch facts.audioOn {
    case .selfDevice: .withScreen
    case .otherDevice, .cast: .bringHere
    case .none: .off
    }
    let formatOptions = StreamAudioPreset.allCases.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.audioLabel($0, words: words))
    }
    let captureOptions = StreamSoundStrategyPreset.allCases.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.soundStrategyLabel($0, words: words))
    }
    return PlayAudioStreamSheetState(
        title: words.audioStreamTitle,
        doneTitle: words.done,
        healthSectionTitle: words.audioLiveHealthSection,
        routeSectionTitle: words.audioStreamRouteSection,
        outputSectionTitle: words.audioOutputDeviceSection,
        localMuteLabel: words.audioLocalMuteLabel,
        localMuteHint: words.audioLocalMuteHint,
        locallyMuted: facts.locallyMuted,
        isSatellite: isSatellite,
        hostSupportsSound: facts.hostSupportsSound,
        audioOnOtherDevice: isSatellite && facts.audioOn == .otherDevice,
        bringSoundHereTitle: words.bringSoundHereAction,
        withScreenTitle: words.withTheScreen,
        soundOffTitle: words.soundOff,
        selectedRoute: selectedRoute,
        soundFormatLabel: words.soundFormatLabel,
        soundFormatOptions: formatOptions,
        soundCaptureLabel: words.soundCaptureLabel,
        soundCaptureOptions: captureOptions,
        soundCaptureLocked: facts.strategyLockedByHost,
        soundCaptureLockedNote: facts.strategyLockedByHost ? words.soundStrategyLockedNote : nil,
        canSaveSession: hasLiveOverrides,
        saveForGameTitle: (hasLiveOverrides && canSaveForGame) ? words.saveForThisGame : nil,
        saveForPcTitle: hasLiveOverrides ? words.saveForThisPc : nil,
        resetTitle: hasLiveOverrides ? words.resetToDefault : nil,
        currentSettings: settings
    )
}

/// Builds 2 Hz live audio health rows from `AudioStreamFacts` + lock-free `AudioHealthMetrics`.
func playAudioStreamLiveRows(
    facts: AudioStreamFacts,
    health: AudioHealthMetrics,
    locale: Locale = .current,
    words: L10n = .app
) -> [AudioHealthFactRow] {
    let status = resolveAudioStatusRow(facts: facts, health: health, words: words)
    var rows = [status]
    let channels = max(facts.channels, health.channels)
    let layoutText = audioChannelLayoutText(channels)
    var formatParts = ["Opus", "48 kHz", "5 ms", layoutText]
    if let kbps = facts.bitrateKbps, kbps > 0 {
        formatParts.append("\(kbps) kbps")
    }
    rows.append(AudioHealthFactRow(
        id: "format",
        label: words.audioFormatLabel,
        value: formatParts.joined(separator: lineSeparator)
    ))
    if !facts.isMoonlight, let strategy = resolveCaptureStrategyValue(facts: facts, locale: locale, words: words) {
        rows.append(AudioHealthFactRow(id: "capture", label: words.soundCaptureLabel, value: strategy))
    }
    let queued = String(format: "%.1f", locale: locale, health.queuedMs)
    let target = String(format: "%.1f", locale: locale, health.targetMs)
    rows.append(AudioHealthFactRow(
        id: "buffer",
        label: words.audioBufferLabel,
        value: "\(queued) / \(target) ms"
    ))
    let burst = String(format: "%.1f", locale: locale, health.hardwareBurstMs)
    rows.append(AudioHealthFactRow(
        id: "burst",
        label: words.audioHardwareBurstLabel,
        value: "\(burst) ms"
    ))
    rows.append(AudioHealthFactRow(
        id: "underruns",
        label: words.audioUnderrunsLabel,
        value: "\(health.underrunFrames)",
        valueColor: health.underrunFrames > 0 ? DishTheme.warning : DishTheme.onSurface
    ))
    return rows
}

private func resolveAudioStatusRow(
    facts: AudioStreamFacts,
    health: AudioHealthMetrics,
    words: L10n
) -> AudioHealthFactRow {
    if !facts.hostSupportsSound {
        return AudioHealthFactRow(id: "status", label: words.audioStatusLabel, value: words.soundNotSupported, valueColor: DishTheme.muted)
    }
    if facts.locallyMuted || health.locallyMuted {
        return AudioHealthFactRow(
            id: "status", label: words.audioStatusLabel, value: words.audioMutedLocallyStatus, valueColor: DishTheme.warning
        )
    }
    if !facts.isMoonlight {
        switch facts.audioOn {
        case .otherDevice:
            return AudioHealthFactRow(
                id: "status", label: words.audioStatusLabel, value: words.onAnotherDevice, valueColor: DishTheme.warning
            )
        case .cast:
            let target = facts.castTargetName ?? words.tvGeneric
            return AudioHealthFactRow(
                id: "status", label: words.audioStatusLabel, value: words.audioPlayingOnTarget(target), valueColor: DishTheme.primary
            )
        case .none:
            return AudioHealthFactRow(id: "status", label: words.audioStatusLabel, value: words.soundOff, valueColor: DishTheme.muted)
        case .selfDevice:
            break
        }
    }
    if health.isPlaying || health.bufferedFrames > 0 {
        return AudioHealthFactRow(
            id: "status", label: words.audioStatusLabel, value: words.audioPlayingStatus, valueColor: DishTheme.success
        )
    }
    return AudioHealthFactRow(id: "status", label: words.audioStatusLabel, value: words.audioWaitingStatus, valueColor: DishTheme.muted)
}

private func resolveCaptureStrategyValue(
    facts: AudioStreamFacts,
    locale: Locale,
    words: L10n
) -> String? {
    let label: String? = switch facts.activeStrategy {
    case "virtual_sink": words.virtualSound
    case "loopback_shared": words.sharedSpeakers
    default: nil
    }
    guard let label else { return nil }
    if let periodMs = facts.hostPeriodMs, periodMs > 0 {
        let formatted = String(format: "%.1f ms", locale: locale, periodMs)
        return [label, formatted].joined(separator: lineSeparator)
    }
    return label
}

func audioChannelLayoutText(_ channels: Int) -> String {
    switch channels {
    case 8: "7.1"
    case 6: "5.1"
    default: "2.0"
    }
}
