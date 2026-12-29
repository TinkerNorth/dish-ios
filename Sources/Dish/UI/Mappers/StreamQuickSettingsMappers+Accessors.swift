// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Convenience forwarding accessors on `StreamQuickSettingsState` keeping view
/// bindings concise while keeping `streamQuickSettingsState` under the SwiftLint
/// function-length budget.
extension StreamQuickSettingsState {
    var showsAudioSection: Bool {
        !isLiveSession
    }

    var showsSessionMode: Bool {
        isSatellite
    }

    var resolutionLabel: String {
        labels.resolution
    }

    var frameRateLabel: String {
        labels.frameRate
    }

    var hdrLabel: String {
        labels.hdr
    }

    var bitrateLabel: String {
        labels.bitrate
    }

    var pacingLabel: String {
        labels.pacing
    }

    var codecLabel: String {
        labels.codec
    }

    var colorLabel: String {
        labels.color
    }

    var audioLabel: String {
        labels.audio
    }

    var soundStrategyLabel: String {
        labels.soundStrategy
    }

    var displayStrategyLabel: String {
        labels.displayStrategy
    }

    var sessionModeLabel: String {
        labels.sessionMode
    }

    var virtualDisplayLabel: String {
        labels.virtualDisplay
    }

    var protocolLabel: String {
        labels.protocolKey
    }

    var resolutions: [QuickSettingOption<StreamResolutionPreset>] {
        options.resolutions
    }

    var frameRates: [QuickSettingOption<StreamFrameRatePreset>] {
        options.frameRates
    }

    var hdrModes: [QuickSettingOption<StreamHdrPreset>] {
        options.hdrModes
    }

    var bitrates: [QuickSettingOption<StreamBitratePreset>] {
        options.bitrates
    }

    var pacingModes: [QuickSettingOption<StreamPacingMode>] {
        options.pacingModes
    }

    var codecs: [QuickSettingOption<StreamCodecPreset>] {
        options.codecs
    }

    var colorModes: [QuickSettingOption<StreamColorPreset>] {
        options.colorModes
    }

    var audioModes: [QuickSettingOption<StreamAudioPreset>] {
        options.audioModes
    }

    var soundStrategies: [QuickSettingOption<StreamSoundStrategyPreset>] {
        options.soundStrategies
    }

    var displayStrategies: [QuickSettingOption<StreamDisplayStrategyPreset>] {
        options.displayStrategies
    }

    var sessionModes: [QuickSettingOption<StreamSessionModePreset>] {
        options.sessionModes
    }

    var protocols: [QuickSettingOption<HostProtocolKind?>] {
        options.protocols
    }
}
