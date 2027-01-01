// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine

/// What Select does to one knob of `TVStreamSettingsGrid`: the option after
/// the current one, and the first again after the last. A value the device
/// does not offer goes to the first option; Mute, which no picker offers any
/// more, steps as Auto does.
package func tvStreamSettingStep(
    _ knob: StreamSettingKnob,
    from current: StreamQuickSettings,
    gate: StreamCapabilityGate
) -> (inout StreamQuickSettings) -> Void {
    switch knob {
    case .resolution:
        let next = tvOption(after: current.resolution, in: StreamResolutionPreset.allCases)
        return { $0.resolution = next }
    case .frameRate:
        let next = tvOption(after: current.frameRate, in: gate.allowedFrameRates)
        return { $0.frameRate = next }
    case .hdr:
        let next = tvOption(after: current.hdr, in: gate.allowedHdrModes)
        return { $0.hdr = next }
    case .bitrate:
        let next = tvOption(after: current.bitrate, in: StreamBitratePreset.allCases)
        return {
            $0.bitrate = next
            $0.bitrateMbps = next.mbps
        }
    case .pacingMode:
        let next = tvOption(after: current.pacingMode, in: StreamPacingMode.allCases)
        return { $0.pacingMode = next }
    case .codec:
        let next = tvOption(after: current.codec, in: gate.allowedCodecs)
        return { $0.codec = next }
    case .color:
        let next = tvOption(after: current.color, in: gate.allowedColorModes)
        return { $0.color = next }
    case .audio:
        let next = tvOption(after: current.audio == .mute ? .auto : current.audio, in: StreamAudioPreset.selectableCases)
        return { $0.audio = next }
    case .soundStrategy:
        let next = tvOption(after: current.soundStrategy, in: StreamSoundStrategyPreset.allCases)
        return { $0.soundStrategy = next }
    case .displayStrategy:
        let next = tvOption(after: current.displayStrategy, in: StreamDisplayStrategyPreset.allCases)
        return { $0.displayStrategy = next }
    case .sessionMode:
        let next = tvOption(after: current.sessionMode, in: StreamSessionModePreset.allCases)
        return { $0.sessionMode = next }
    }
}

private func tvOption<T: Equatable>(after current: T, in all: [T]) -> T {
    guard let index = all.firstIndex(of: current) else { return all.first ?? current }
    return all[(index + 1) % all.count]
}
