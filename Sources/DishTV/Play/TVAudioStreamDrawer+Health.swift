// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Isolated 2 Hz live audio health readout & captured-channel mismatch banner
/// for `TVAudioStreamDrawer` (`D-105`, `D-110`).
struct TVAudioHealthLeaf: View {
    let pcId: String
    let facts: AudioStreamFacts
    let requestedAudio: StreamAudioPreset

    @Environment(AppModel.self) private var model
    private let words = L10n.app

    var body: some View {
        let health = model.audioStreamHealth(for: pcId)
        let channels = (health.isPlaying && health.channels > 0) ? health.channels : facts.channels
        let frameMs = max(Int(health.frameDurationMs.rounded()), 5)
        let layout = tvAudioLayoutText(channels)
        let bitratePart = facts.bitrateKbps.map { "\($0) kbps" }
        let formatText = ["Opus", "48 kHz", "\(frameMs) ms", layout, bitratePart]
            .compactMap(\.self)
            .joined(separator: lineSeparator)
        let queued = String(format: "%.1f", locale: Locale.current, health.queuedMs)
        let target = String(format: "%.1f", locale: Locale.current, health.targetMs)
        let burst = String(format: "%.1f", locale: Locale.current, health.hardwareBurstMs)
        let deviceName = health.outputDeviceName.isEmpty ? facts.outputDeviceName : health.outputDeviceName
        let hwMax = max(health.hardwareMaxOutputChannels, facts.hardwareMaxOutputChannels)
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            if let mismatch = capturedMismatchText {
                Text(mismatch)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.warning)
                    .padding(.bottom, DishSpace.s2)
            }
            healthLine(words.audioStatusLabel, statusText(health: health), color: statusColor(health: health))
            healthLine(words.audioFormatLabel, formatText)
            if !deviceName.isEmpty {
                healthLine(words.audioOutputDeviceLabel, "\(deviceName) (\(tvAudioLayoutText(hwMax)))")
            }
            if !facts.isMoonlight, let strategy = captureStrategyText {
                healthLine(words.soundCaptureLabel, strategy)
            }
            healthLine(words.audioBufferLabel, "\(queued) / \(target) ms")
            healthLine(words.audioHardwareBurstLabel, "\(burst) ms")
            healthLine(
                words.audioUnderrunsLabel,
                "\(health.underrunFrames)",
                color: health.underrunFrames > 0 ? DishTheme.warning : DishTheme.onSurface
            )
        }
    }

    private var capturedMismatchText: String? {
        guard !facts.isMoonlight, let captured = facts.capturedChannels, captured > 0 else { return nil }
        let desired = requestedAudio.channels ?? max(facts.channels, facts.hardwareMaxOutputChannels)
        guard desired > captured else { return nil }
        return words.audioCapturedStereoBanner(tvAudioLayoutText(captured), tvAudioLayoutText(desired))
    }

    private var captureStrategyText: String? {
        let label: String? = switch facts.activeStrategy {
        case "virtual_sink": words.virtualSound
        case "loopback_shared": words.sharedSpeakers
        default: nil
        }
        guard let label else { return nil }
        if let periodMs = facts.hostPeriodMs, periodMs > 0 {
            let formatted = String(format: "%.1f ms", locale: Locale.current, periodMs)
            return [label, formatted].joined(separator: lineSeparator)
        }
        return label
    }

    private func statusText(health: AudioHealthMetrics) -> String {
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

    private func statusColor(health: AudioHealthMetrics) -> Color {
        if facts.recovering || facts.locallyMuted || health.locallyMuted || (!facts.isMoonlight && facts.audioOn == .otherDevice) {
            return DishTheme.warning
        }
        if health.isPlaying || health.bufferedFrames > 0 {
            return DishTheme.success
        }
        return DishTheme.muted
    }

    private func healthLine(_ label: String, _ value: String, color: Color = DishTheme.onSurface) -> some View {
        HStack(spacing: DishSpace.s3) {
            Text(label)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
            Spacer(minLength: DishSpace.s2)
            Text(value)
                .font(DishFont.monoDetail)
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
        }
    }
}

func tvAudioLayoutText(_ channels: Int) -> String {
    switch channels {
    case 8: "7.1"
    case 6: "5.1"
    default: "2.0"
    }
}
