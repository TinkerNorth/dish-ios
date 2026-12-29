// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Pure derived row list & mismatch banner for `TVAudioHealthLeaf`.
package struct TVAudioHealthState {
    package struct Row: Identifiable {
        package let id: String
        package let label: String
        package let value: String
        package let color: Color
    }

    package let mismatchText: String?
    package let rows: [Row]
}

package func tvAudioLayoutText(_ channels: Int) -> String {
    switch channels {
    case 8: "7.1"
    case 6: "5.1"
    default: "2.0"
    }
}

package func tvAudioHealthState(
    facts: AudioStreamFacts,
    health: AudioHealthMetrics,
    requestedAudio: StreamAudioPreset,
    words: L10n = .app
) -> TVAudioHealthState {
    let channels = (health.isPlaying && health.channels > 0) ? health.channels : facts.channels
    let frameMs = max(Int(health.frameDurationMs.rounded()), 5)
    let bitratePart = facts.bitrateKbps.map { "\($0) kbps" }
    let formatText = ["Opus", "48 kHz", "\(frameMs) ms", tvAudioLayoutText(channels), bitratePart]
        .compactMap(\.self)
        .joined(separator: lineSeparator)
    let deviceName = health.outputDeviceName.isEmpty ? facts.outputDeviceName : health.outputDeviceName
    let hwMax = max(health.hardwareMaxOutputChannels, facts.hardwareMaxOutputChannels)
    var rows: [TVAudioHealthState.Row] = [
        .init(
            id: "status",
            label: words.audioStatusLabel,
            value: tvAudioStatusText(facts: facts, health: health, words: words),
            color: tvAudioStatusColor(facts: facts, health: health)
        ),
        .init(id: "format", label: words.audioFormatLabel, value: formatText, color: DishTheme.onSurface)
    ]
    if !deviceName.isEmpty {
        rows.append(.init(
            id: "device",
            label: words.audioOutputDeviceLabel,
            value: "\(deviceName) (\(tvAudioLayoutText(hwMax)))",
            color: DishTheme.onSurface
        ))
    }
    if !facts.isMoonlight, let strategy = tvAudioCaptureStrategyText(facts: facts, words: words) {
        rows.append(.init(id: "capture", label: words.soundCaptureLabel, value: strategy, color: DishTheme.onSurface))
    }
    let queued = tvFormatTenths(health.queuedMs)
    let target = tvFormatTenths(health.targetMs)
    let burst = tvFormatTenths(health.hardwareBurstMs)
    rows.append(.init(id: "buffer", label: words.audioBufferLabel, value: "\(queued) / \(target) ms", color: DishTheme.onSurface))
    rows.append(.init(id: "burst", label: words.audioHardwareBurstLabel, value: "\(burst) ms", color: DishTheme.onSurface))
    rows.append(.init(
        id: "underruns",
        label: words.audioUnderrunsLabel,
        value: "\(health.underrunFrames)",
        color: health.underrunFrames > 0 ? DishTheme.warning : DishTheme.onSurface
    ))
    return TVAudioHealthState(
        mismatchText: tvAudioCapturedMismatchText(facts: facts, requestedAudio: requestedAudio, words: words),
        rows: rows
    )
}

/// Pure derived view state for `TVAudioStreamDrawer`.
package struct TVAudioStreamDrawerState {
    package let hasPendingApply: Bool
    package let showBringHere: Bool
    package let localMuteValue: String
    package let localMuteColor: Color
    package let showSatelliteRouting: Bool
    package let showAudioSource: Bool
    package let showMoonlightNote: Bool
    package let routeValue: String
    package let audioSourceValue: String
    package let soundFormatValue: String
    package let showCaptureRow: Bool
    package let captureValue: String
    package let captureColor: Color
    package let captureLocked: Bool
    package let currentRoute: PlayAudioRouteChoice
    package let currentSource: ScreenAudioSourceV8
}

package func tvAudioNormalizedPreset(_ audio: StreamAudioPreset) -> StreamAudioPreset {
    audio == .mute ? .auto : audio
}

package func tvAudioStreamDrawerState(
    facts: AudioStreamFacts,
    currentSettings: StreamQuickSettings,
    draftAudio: StreamAudioPreset,
    draftStrategy: StreamSoundStrategyPreset,
    words: L10n = .app
) -> TVAudioStreamDrawerState {
    let baseAudio = tvAudioNormalizedPreset(currentSettings.audio)
    let route = tvAudioCurrentRoute(facts: facts)
    let source = facts.audioSourceV8 ?? .systemDefault
    let formatValue: String = if draftAudio == .auto, !facts.outputDeviceName.isEmpty {
        words.audioAutoOutputSummary(tvAudioLayoutText(facts.hardwareMaxOutputChannels), facts.outputDeviceName)
    } else {
        StreamSettingsFormatting.audioLabel(draftAudio, words: words)
    }
    return TVAudioStreamDrawerState(
        hasPendingApply: draftAudio != baseAudio,
        showBringHere: !facts.isMoonlight && facts.audioOn == .otherDevice,
        localMuteValue: facts.locallyMuted ? words.audioMutedLocallyStatus : words.soundOn,
        localMuteColor: facts.locallyMuted ? DishTheme.warning : DishTheme.onSurface,
        showSatelliteRouting: !facts.isMoonlight && facts.hostSupportsSound,
        showAudioSource: !facts.isMoonlight && facts.hostSupportsSound && facts.speaksProtocol8,
        showMoonlightNote: facts.isMoonlight,
        routeValue: tvAudioRouteLabel(route, words: words),
        audioSourceValue: tvAudioSourceLabel(source, words: words),
        soundFormatValue: formatValue,
        showCaptureRow: !facts.isMoonlight,
        captureValue: StreamSettingsFormatting.soundStrategyLabel(draftStrategy, words: words),
        captureColor: facts.strategyLockedByHost ? DishTheme.disabled : DishTheme.onSurface,
        captureLocked: facts.strategyLockedByHost,
        currentRoute: route,
        currentSource: source
    )
}

package func tvShiftedOption<T: Equatable>(_ current: T, by delta: Int, in options: [T]) -> T {
    guard !options.isEmpty else { return current }
    let idx = options.firstIndex(of: current) ?? 0
    let count = options.count
    return options[((idx + delta) % count + count) % count]
}

private func tvAudioCapturedMismatchText(
    facts: AudioStreamFacts,
    requestedAudio: StreamAudioPreset,
    words: L10n
) -> String? {
    guard !facts.isMoonlight, let captured = facts.capturedChannels, captured > 0 else { return nil }
    let desired = requestedAudio.channels ?? max(facts.channels, facts.hardwareMaxOutputChannels)
    guard desired > captured else { return nil }
    return words.audioCapturedStereoBanner(tvAudioLayoutText(captured), tvAudioLayoutText(desired))
}

private func tvAudioCaptureStrategyText(facts: AudioStreamFacts, words: L10n) -> String? {
    let label: String? = switch facts.activeStrategy {
    case "virtual_sink": words.virtualSound
    case "loopback_shared": words.sharedSpeakers
    default: nil
    }
    guard let label else { return nil }
    if let periodMs = facts.hostPeriodMs, periodMs > 0 {
        let formatted = "\(tvFormatTenths(periodMs)) ms"
        return [label, formatted].joined(separator: lineSeparator)
    }
    return label
}

private func tvAudioStatusText(facts: AudioStreamFacts, health: AudioHealthMetrics, words: L10n) -> String {
    if facts.recovering {
        return words.audioRecoveringStatus
    }
    if facts.locallyMuted || health.locallyMuted {
        return words.audioMutedLocallyStatus
    }
    if !facts.isMoonlight, facts.audioOn == .otherDevice {
        return words.onAnotherDevice
    }
    if !facts.isMoonlight, facts.audioOn == .none {
        return words.soundOff
    }
    if health.isPlaying || health.bufferedFrames > 0 {
        return words.audioPlayingStatus
    }
    return words.audioWaitingStatus
}

private func tvAudioStatusColor(facts: AudioStreamFacts, health: AudioHealthMetrics) -> Color {
    if facts.recovering || facts.locallyMuted || health.locallyMuted || (!facts.isMoonlight && facts.audioOn == .otherDevice) {
        return DishTheme.warning
    }
    if health.isPlaying || health.bufferedFrames > 0 {
        return DishTheme.success
    }
    return DishTheme.muted
}

private func tvAudioCurrentRoute(facts: AudioStreamFacts) -> PlayAudioRouteChoice {
    if let routeV8 = facts.audioRouteV8 {
        switch routeV8 {
        case .withStream, .deviceOnly: return .withScreen
        case .both: return .both
        case .pcOnly: return .pcOnly
        case .off: return .off
        }
    }
    return facts.audioOn == .selfDevice ? .withScreen : .off
}

private func tvAudioRouteLabel(_ choice: PlayAudioRouteChoice, words: L10n) -> String {
    switch choice {
    case .withScreen, .bringHere: words.audioRouteThisDeviceOnly
    case .both: words.audioRouteHereAndPc
    case .pcOnly: words.audioRoutePcSpeakersOnly
    case .off: words.off
    }
}

private func tvAudioSourceLabel(_ source: ScreenAudioSourceV8, words: L10n) -> String {
    switch source {
    case .systemDefault: words.audioSourceSystem
    case .appProcess: words.audioSourceApp
    case .excludeVoice: words.audioSourceExcludeVoice
    }
}
