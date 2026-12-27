// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Picker option for a Stream Quick Settings control (`D-101`).
struct QuickSettingOption<Value: Hashable>: Equatable, Identifiable {
    let value: Value
    let title: String

    var id: Value {
        value
    }
}

/// Complete state for the 6-control Stream Quick Settings sheet & PC detail section.
struct StreamQuickSettingsState: Equatable {
    let title: String
    let doneTitle: String
    let resetTitle: String
    let canReset: Bool
    let resolutionLabel: String
    let frameRateLabel: String
    let bitrateLabel: String
    let codecLabel: String
    let hdrLabel: String
    let audioLabel: String
    let virtualDisplayLabel: String
    let protocolLabel: String
    let resolutions: [QuickSettingOption<StreamResolutionPreset>]
    let frameRates: [QuickSettingOption<StreamFrameRatePreset>]
    let bitrates: [QuickSettingOption<StreamBitratePreset>]
    let codecs: [QuickSettingOption<StreamCodecPreset>]
    let hdrModes: [QuickSettingOption<StreamHdrPreset>]
    let audioModes: [QuickSettingOption<StreamAudioPreset>]
    let protocols: [QuickSettingOption<HostProtocolKind?>]
    let current: StreamQuickSettings
}

func streamQuickSettingsState(
    current: StreamQuickSettings,
    words: L10n = .app
) -> StreamQuickSettingsState {
    StreamQuickSettingsState(
        title: words.streamQualityTitle,
        doneTitle: words.done,
        resetTitle: words.resetToAuto,
        canReset: current != .defaults,
        resolutionLabel: words.resolutionLabel,
        frameRateLabel: words.frameRateLabel,
        bitrateLabel: words.bitrateLabel,
        codecLabel: words.codecLabel,
        hdrLabel: words.hdrLabel,
        audioLabel: words.soundLabel,
        virtualDisplayLabel: words.virtualDisplay,
        protocolLabel: words.protocolKey,
        resolutions: quickResolutionOptions(words: words),
        frameRates: quickFrameRateOptions(words: words),
        bitrates: quickBitrateOptions(words: words),
        codecs: quickCodecOptions(words: words),
        hdrModes: [
            QuickSettingOption(value: .auto, title: words.moonlightAuto),
            QuickSettingOption(value: .on, title: words.hdrLabel),
            QuickSettingOption(value: .off, title: words.off)
        ],
        audioModes: [
            QuickSettingOption(value: .auto, title: words.moonlightAuto),
            QuickSettingOption(value: .stereo, title: words.audioStereo),
            QuickSettingOption(value: .surround51, title: words.audioSurround51),
            QuickSettingOption(value: .surround71, title: words.audioSurround71),
            QuickSettingOption(value: .mute, title: words.muteAction)
        ],
        protocols: [
            QuickSettingOption(value: nil, title: words.moonlightAuto),
            QuickSettingOption(value: .satellite, title: words.setupSatellite),
            QuickSettingOption(value: .moonlight, title: words.moonlight)
        ],
        current: current
    )
}

private func quickResolutionOptions(words: L10n) -> [QuickSettingOption<StreamResolutionPreset>] {
    [
        QuickSettingOption(value: .auto, title: words.moonlightAuto),
        QuickSettingOption(value: .p720, title: "720p"),
        QuickSettingOption(value: .p1080, title: "1080p"),
        QuickSettingOption(value: .p1440, title: "1440p"),
        QuickSettingOption(value: .p4k, title: "4K")
    ]
}

private func quickFrameRateOptions(words: L10n) -> [QuickSettingOption<StreamFrameRatePreset>] {
    [
        QuickSettingOption(value: .auto, title: words.moonlightAuto),
        QuickSettingOption(value: .fps30, title: words.framesPerSecond(30)),
        QuickSettingOption(value: .fps60, title: words.framesPerSecond(60)),
        QuickSettingOption(value: .fps90, title: words.framesPerSecond(90)),
        QuickSettingOption(value: .fps120, title: words.framesPerSecond(120))
    ]
}

private func quickBitrateOptions(words: L10n) -> [QuickSettingOption<StreamBitratePreset>] {
    [
        QuickSettingOption(value: .auto, title: words.moonlightAuto),
        QuickSettingOption(value: .mbps10, title: words.telemetryMbps("10")),
        QuickSettingOption(value: .mbps20, title: words.telemetryMbps("20")),
        QuickSettingOption(value: .mbps35, title: words.telemetryMbps("35")),
        QuickSettingOption(value: .mbps50, title: words.telemetryMbps("50")),
        QuickSettingOption(value: .mbps80, title: words.telemetryMbps("80")),
        QuickSettingOption(value: .mbps120, title: words.telemetryMbps("120"))
    ]
}

private func quickCodecOptions(words: L10n) -> [QuickSettingOption<StreamCodecPreset>] {
    [
        QuickSettingOption(value: .auto, title: words.moonlightAuto),
        QuickSettingOption(value: .av1, title: "AV1"),
        QuickSettingOption(value: .hevc, title: "HEVC"),
        QuickSettingOption(value: .h264, title: "H.264")
    ]
}

/// One hardware/modifier key chip in the Desktop Mode keyboard accessory bar.
struct DesktopKeyChipState: Equatable, Identifiable {
    let id: String
    let label: String
    let hidUsage: UInt16
}

/// Desktop Mode touch layer & soft keyboard bar state (`D-99`).
struct DesktopOverlayState: Equatable {
    let touchStyle: DesktopTouchStyle
    let touchStyleLabel: String
    let trackpadTitle: String
    let directTouchTitle: String
    let keyboardTitle: String
    let doneTitle: String
    let isDirectTouch: Bool
    let keyChips: [DesktopKeyChipState]
}

func desktopOverlayState(touchStyle: DesktopTouchStyle, words: L10n = .app) -> DesktopOverlayState {
    DesktopOverlayState(
        touchStyle: touchStyle,
        touchStyleLabel: words.touchStyleLabel,
        trackpadTitle: words.trackpadStyle,
        directTouchTitle: words.directTouchStyle,
        keyboardTitle: words.keyboardLabel,
        doneTitle: words.done,
        isDirectTouch: touchStyle == .directTouch,
        keyChips: [
            DesktopKeyChipState(id: "esc", label: "Esc", hidUsage: 0x29),
            DesktopKeyChipState(id: "tab", label: "Tab", hidUsage: 0x2B),
            DesktopKeyChipState(id: "ctrl", label: "Ctrl", hidUsage: 0xE0),
            DesktopKeyChipState(id: "alt", label: "Alt", hidUsage: 0xE2),
            DesktopKeyChipState(id: "win", label: "Win", hidUsage: 0xE3),
            DesktopKeyChipState(id: "left", label: "←", hidUsage: 0x50),
            DesktopKeyChipState(id: "up", label: "↑", hidUsage: 0x52),
            DesktopKeyChipState(id: "down", label: "↓", hidUsage: 0x51),
            DesktopKeyChipState(id: "right", label: "→", hidUsage: 0x4F)
        ]
    )
}

/// True when a relative pointer move carries a non-zero step on either axis.
func hasPointerDelta(dx: Int16, dy: Int16) -> Bool {
    dx != 0 || dy != 0
}

/// True when any modal sheet or popover attached to the Command Overlay is open.
func pictureOverlayAnyModalOpen(closingDialog: Bool, controlsOpen: Bool, quickSettingsOpen: Bool, switchAppOpen: Bool) -> Bool {
    closingDialog || controlsOpen || quickSettingsOpen || switchAppOpen
}

/// Actionable single-fix diagnostic banner displayed over a live stream (`D-102`).
struct PictureDiagnosticBannerState: Equatable {
    let fix: StreamDiagnosticFix
    let message: String
    let actionTitle: String
}

func pictureDiagnosticBannerState(
    _ fix: StreamDiagnosticFix?,
    locale: Locale = .current,
    words: L10n = .app
) -> PictureDiagnosticBannerState? {
    guard let fix else { return nil }
    switch fix {
    case let .udpPortBlocked(port):
        return PictureDiagnosticBannerState(
            fix: fix,
            message: words.diagnosticUdpBlocked(port),
            actionTitle: words.tryAgain
        )
    case .headlessDisplayOff:
        return PictureDiagnosticBannerState(
            fix: fix,
            message: words.diagnosticDisplayOff,
            actionTitle: words.enableVirtualDisplayAction
        )
    case let .sustainedPacketLoss(loss):
        let formatted = String(format: "%.1f", locale: locale, loss)
        return PictureDiagnosticBannerState(
            fix: fix,
            message: words.diagnosticHighLoss(formatted),
            actionTitle: words.lowerBitrateAction
        )
    case let .decoderFallbackToH264(codec):
        return PictureDiagnosticBannerState(
            fix: fix,
            message: words.diagnosticDecoderFailed(codec),
            actionTitle: words.switchToH264Action
        )
    }
}
