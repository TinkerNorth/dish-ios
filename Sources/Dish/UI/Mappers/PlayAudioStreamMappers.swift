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

/// Complete declarative state for `PlayAudioStreamSheet` (`D-105`, `D-110`).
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
    let routeOptions: [QuickSettingOption<PlayAudioRouteChoice>]
    let selectedRoute: PlayAudioRouteChoice
    let showsAudioSource: Bool
    let audioSourceLabel: String
    let audioSourceOptions: [QuickSettingOption<ScreenAudioSourceV8>]
    let selectedAudioSource: ScreenAudioSourceV8
    let moonlightRoutingNote: String?
    let capturedMismatchBanner: String?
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
    let options = audioStreamPickerOptions(facts: facts, words: words)
    return PlayAudioStreamSheetState(
        title: words.audioStreamTitle,
        doneTitle: words.done,
        healthSectionTitle: words.audioLiveHealthSection,
        routeSectionTitle: words.whereSoundPlaysSection,
        outputSectionTitle: words.audioOutputDeviceSection,
        localMuteLabel: words.audioLocalMuteLabel,
        localMuteHint: words.audioLocalMuteHint,
        locallyMuted: facts.locallyMuted,
        isSatellite: isSatellite,
        hostSupportsSound: facts.hostSupportsSound,
        audioOnOtherDevice: isSatellite && facts.audioOn == .otherDevice,
        bringSoundHereTitle: words.bringSoundHereAction,
        routeOptions: options.routes,
        selectedRoute: resolveSelectedAudioRoute(facts: facts),
        showsAudioSource: isSatellite && facts.speaksProtocol8 && facts.hostSupportsSound,
        audioSourceLabel: words.audioSourceLabel,
        audioSourceOptions: options.sources,
        selectedAudioSource: facts.audioSourceV8 ?? .systemDefault,
        moonlightRoutingNote: isSatellite ? nil : words.audioMoonlightRoutingNote,
        capturedMismatchBanner: resolveCapturedChannelMismatch(facts: facts, settings: settings, words: words),
        soundFormatLabel: words.soundFormatLabel,
        soundFormatOptions: options.formats,
        soundCaptureLabel: words.soundCaptureLabel,
        soundCaptureOptions: options.captures,
        soundCaptureLocked: facts.strategyLockedByHost,
        soundCaptureLockedNote: facts.strategyLockedByHost ? words.soundStrategyLockedNote : nil,
        canSaveSession: hasLiveOverrides,
        saveForGameTitle: (hasLiveOverrides && canSaveForGame) ? words.saveAudioForThisGame : nil,
        saveForPcTitle: hasLiveOverrides ? words.saveAudioForThisPc : nil,
        resetTitle: hasLiveOverrides ? words.resetAudioToDefault : nil,
        currentSettings: settings
    )
}

private func audioStreamPickerOptions(
    facts: AudioStreamFacts,
    words: L10n
) -> (
    formats: [QuickSettingOption<StreamAudioPreset>],
    captures: [QuickSettingOption<StreamSoundStrategyPreset>],
    routes: [QuickSettingOption<PlayAudioRouteChoice>],
    sources: [QuickSettingOption<ScreenAudioSourceV8>]
) {
    let formats = StreamAudioPreset.selectableCases.map { preset in
        let title: String = if preset == .auto, !facts.outputDeviceName.isEmpty {
            words.audioAutoOutputSummary(
                audioChannelLayoutText(facts.hardwareMaxOutputChannels),
                facts.outputDeviceName
            )
        } else {
            StreamSettingsFormatting.audioLabel(preset, words: words)
        }
        return QuickSettingOption(value: preset, title: title)
    }
    let captures = StreamSoundStrategyPreset.allCases.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.soundStrategyLabel($0, words: words))
    }
    let routes: [QuickSettingOption<PlayAudioRouteChoice>] = [
        QuickSettingOption(value: .withScreen, title: words.audioRouteThisDeviceOnly),
        QuickSettingOption(value: .both, title: words.audioRouteHereAndPc),
        QuickSettingOption(value: .pcOnly, title: words.audioRoutePcSpeakersOnly),
        QuickSettingOption(value: .off, title: words.off)
    ]
    let sources: [QuickSettingOption<ScreenAudioSourceV8>] = [
        QuickSettingOption(value: .systemDefault, title: words.audioSourceSystem),
        QuickSettingOption(value: .appProcess, title: words.audioSourceApp),
        QuickSettingOption(value: .excludeVoice, title: words.audioSourceExcludeVoice)
    ]
    return (formats, captures, routes, sources)
}

private func resolveSelectedAudioRoute(facts: AudioStreamFacts) -> PlayAudioRouteChoice {
    if let routeV8 = facts.audioRouteV8 {
        switch routeV8 {
        case .withStream, .deviceOnly: return .withScreen
        case .both: return .both
        case .pcOnly: return .pcOnly
        case .off: return .off
        }
    }
    switch facts.audioOn {
    case .selfDevice: return .withScreen
    case .otherDevice, .cast: return .bringHere
    case .none: return .off
    }
}

private func resolveCapturedChannelMismatch(
    facts: AudioStreamFacts,
    settings: StreamQuickSettings,
    words: L10n
) -> String? {
    guard !facts.isMoonlight, let captured = facts.capturedChannels, captured > 0 else { return nil }
    let desired = settings.audio.channels ?? max(facts.channels, facts.hardwareMaxOutputChannels)
    guard desired > captured else { return nil }
    return words.audioCapturedStereoBanner(
        audioChannelLayoutText(captured),
        audioChannelLayoutText(desired)
    )
}

/// Builds 2 Hz live audio health rows from `AudioStreamFacts` + lock-free `AudioHealthMetrics` (`D-110`).
func playAudioStreamLiveRows(
    facts: AudioStreamFacts,
    health: AudioHealthMetrics,
    locale: Locale = .current,
    words: L10n = .app
) -> [AudioHealthFactRow] {
    var rows = [
        resolveAudioStatusRow(facts: facts, health: health, words: words),
        resolveAudioFormatRow(facts: facts, health: health, words: words)
    ]
    if let deviceRow = resolveAudioOutputDeviceRow(facts: facts, health: health, words: words) {
        rows.append(deviceRow)
    }
    if !facts.isMoonlight, let strategy = resolveCaptureStrategyValue(facts: facts, locale: locale, words: words) {
        rows.append(AudioHealthFactRow(id: "capture", label: words.soundCaptureLabel, value: strategy))
    }
    rows.append(contentsOf: resolveAudioBufferRows(health: health, locale: locale, words: words))
    return rows
}

private func resolveAudioFormatRow(
    facts: AudioStreamFacts,
    health: AudioHealthMetrics,
    words: L10n
) -> AudioHealthFactRow {
    let channels = (health.isPlaying && health.channels > 0) ? health.channels : facts.channels
    let frameMs = Int(health.frameDurationMs.rounded())
    var formatParts = ["Opus", "48 kHz", "\(max(frameMs, 5)) ms", audioChannelLayoutText(channels)]
    if let kbps = facts.bitrateKbps, kbps > 0 {
        formatParts.append("\(kbps) kbps")
    }
    return AudioHealthFactRow(
        id: "format",
        label: words.audioFormatLabel,
        value: formatParts.joined(separator: lineSeparator)
    )
}

private func resolveAudioOutputDeviceRow(
    facts: AudioStreamFacts,
    health: AudioHealthMetrics,
    words: L10n
) -> AudioHealthFactRow? {
    let deviceName = health.outputDeviceName.isEmpty ? facts.outputDeviceName : health.outputDeviceName
    guard !deviceName.isEmpty else { return nil }
    let hwMax = max(health.hardwareMaxOutputChannels, facts.hardwareMaxOutputChannels)
    return AudioHealthFactRow(
        id: "outputDevice",
        label: words.audioOutputDeviceLabel,
        value: "\(deviceName) (\(audioChannelLayoutText(hwMax)))"
    )
}

private func resolveAudioBufferRows(
    health: AudioHealthMetrics,
    locale: Locale,
    words: L10n
) -> [AudioHealthFactRow] {
    let queued = String(format: "%.1f", locale: locale, health.queuedMs)
    let target = String(format: "%.1f", locale: locale, health.targetMs)
    let burst = String(format: "%.1f", locale: locale, health.hardwareBurstMs)
    return [
        AudioHealthFactRow(id: "buffer", label: words.audioBufferLabel, value: "\(queued) / \(target) ms"),
        AudioHealthFactRow(id: "burst", label: words.audioHardwareBurstLabel, value: "\(burst) ms"),
        AudioHealthFactRow(
            id: "underruns",
            label: words.audioUnderrunsLabel,
            value: "\(health.underrunFrames)",
            valueColor: health.underrunFrames > 0 ? DishTheme.warning : DishTheme.onSurface
        )
    ]
}

private func resolveAudioStatusRow(
    facts: AudioStreamFacts,
    health: AudioHealthMetrics,
    words: L10n
) -> AudioHealthFactRow {
    if !facts.hostSupportsSound {
        return AudioHealthFactRow(id: "status", label: words.audioStatusLabel, value: words.soundNotSupported, valueColor: DishTheme.muted)
    }
    if facts.recovering {
        return AudioHealthFactRow(
            id: "status",
            label: words.audioStatusLabel,
            value: words.audioRecoveringStatus,
            valueColor: DishTheme.warning
        )
    }
    if facts.locallyMuted || health.locallyMuted {
        return AudioHealthFactRow(
            id: "status",
            label: words.audioStatusLabel,
            value: words.audioMutedLocallyStatus,
            valueColor: DishTheme.warning
        )
    }
    if !facts.isMoonlight, let remoteRow = resolveSatelliteAudioLocationStatusRow(facts: facts, words: words) {
        return remoteRow
    }
    if health.isPlaying || health.bufferedFrames > 0 {
        return AudioHealthFactRow(
            id: "status",
            label: words.audioStatusLabel,
            value: words.audioPlayingStatus,
            valueColor: DishTheme.success
        )
    }
    return AudioHealthFactRow(id: "status", label: words.audioStatusLabel, value: words.audioWaitingStatus, valueColor: DishTheme.muted)
}

private func resolveSatelliteAudioLocationStatusRow(
    facts: AudioStreamFacts,
    words: L10n
) -> AudioHealthFactRow? {
    switch facts.audioOn {
    case .otherDevice:
        AudioHealthFactRow(id: "status", label: words.audioStatusLabel, value: words.onAnotherDevice, valueColor: DishTheme.warning)
    case .cast:
        AudioHealthFactRow(
            id: "status",
            label: words.audioStatusLabel,
            value: words.audioPlayingOnTarget(facts.castTargetName ?? words.tvGeneric),
            valueColor: DishTheme.primary
        )
    case .none:
        AudioHealthFactRow(id: "status", label: words.audioStatusLabel, value: words.soundOff, valueColor: DishTheme.muted)
    case .selfDevice:
        nil
    }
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
