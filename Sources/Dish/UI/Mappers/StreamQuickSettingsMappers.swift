// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Picker option for a Stream Quick Settings control (`D-101`, `D-103`).
struct QuickSettingOption<Value: Hashable>: Equatable, Identifiable {
    let value: Value
    let title: String

    var id: Value {
        value
    }
}

/// Optional badge describing whether a sparse tier inherits (`Default`) or
/// overrides (`Custom`) a specific knob (`D-103`).
struct StreamKnobBadgeState: Equatable {
    let text: String
    let isCustom: Bool
    let tint: Color
}

/// Knob label strings grouped for concise `StreamQuickSettingsState` construction.
struct QuickSettingsLabels: Equatable {
    let resolution: String
    let frameRate: String
    let hdr: String
    let bitrate: String
    let pacing: String
    let codec: String
    let color: String
    let audio: String
    let soundStrategy: String
    let displayStrategy: String
    let sessionMode: String
    let virtualDisplay: String
    let protocolKey: String
}

/// Option lists grouped for concise `StreamQuickSettingsState` construction.
struct QuickSettingsOptions: Equatable {
    let resolutions: [QuickSettingOption<StreamResolutionPreset>]
    let frameRates: [QuickSettingOption<StreamFrameRatePreset>]
    let hdrModes: [QuickSettingOption<StreamHdrPreset>]
    let bitrates: [QuickSettingOption<StreamBitratePreset>]
    let pacingModes: [QuickSettingOption<StreamPacingMode>]
    let codecs: [QuickSettingOption<StreamCodecPreset>]
    let colorModes: [QuickSettingOption<StreamColorPreset>]
    let audioModes: [QuickSettingOption<StreamAudioPreset>]
    let soundStrategies: [QuickSettingOption<StreamSoundStrategyPreset>]
    let displayStrategies: [QuickSettingOption<StreamDisplayStrategyPreset>]
    let sessionModes: [QuickSettingOption<StreamSessionModePreset>]
    let protocols: [QuickSettingOption<HostProtocolKind?>]
}

/// Complete state for the D-103 11-knob Stream Settings sheet & inline sections
/// across Global defaults, Per-PC overrides, Per-Game overrides, and Live Session.
struct StreamQuickSettingsState: Equatable {
    let title: String
    let videoSectionTitle: String
    let audioSectionTitle: String
    let doneTitle: String
    let resetTitle: String
    let canReset: Bool
    let isLiveSession: Bool
    let isSatellite: Bool
    let autoSummary: String
    let scopeFooter: String?
    let saveForGameTitle: String?
    let saveForPcTitle: String?
    let canSaveSession: Bool
    let soundStrategyLocked: Bool
    let soundStrategyLockedNote: String?
    let bitrateExplanation: String
    let bitrateGuideTitle: String
    let bitrateGuideRows: [StreamSettingsFormatting.BitrateGuideRow]
    let savedLegacyBitrateLabel: String?
    let labels: QuickSettingsLabels
    let options: QuickSettingsOptions
    let badges: [StreamSettingKnob: StreamKnobBadgeState]
    let current: StreamQuickSettings

    func badge(for knob: StreamSettingKnob) -> StreamKnobBadgeState? {
        badges[knob]
    }
}

func pcQuickSettingsSheetState(
    pcId: String,
    paired: [ConnectionFact],
    current: StreamQuickSettings,
    display: ScreenDisplayMetrics,
    capabilities: StreamCapabilityGate?,
    sparseOverrides: SparseStreamSettings,
    inherited: StreamQuickSettings,
    words: L10n = .app
) -> StreamQuickSettingsState {
    let isSatellite = paired.first(where: { $0.id == pcId })?.kind != .moonlight
    return streamQuickSettingsState(
        current: current,
        display: display,
        capabilities: capabilities,
        sparseOverrides: sparseOverrides,
        inherited: inherited,
        isSatellite: isSatellite,
        words: words
    )
}

func streamQuickSettingsState(
    current: StreamQuickSettings,
    display: ScreenDisplayMetrics = ScreenDisplayMetrics(),
    capabilities: StreamCapabilityGate? = nil,
    sparseOverrides: SparseStreamSettings? = nil,
    inherited: StreamQuickSettings? = nil,
    isLiveSession: Bool = false,
    hasLiveOverrides: Bool = false,
    canSaveForGame: Bool = false,
    isSatellite: Bool = true,
    soundStrategyLocked: Bool = false,
    titleOverride: String? = nil,
    words: L10n = .app
) -> StreamQuickSettingsState {
    let gate = capabilities ?? StreamCapabilityGate.resolve(display: display)
    let canReset = quickSettingsCanReset(current: current, sparse: sparseOverrides, isLiveSession: isLiveSession, hasLive: hasLiveOverrides)
    let resetTitle: String = if isLiveSession {
        words.resetVideoToDefault
    } else {
        sparseOverrides != nil ? words.resetToDefault : words.resetToAuto
    }
    let bitInfo = resolveBitrateGuidance(current: current, display: display, isSatellite: isSatellite, words: words)
    let defaultTitle = isLiveSession ? words.videoStreamTitle : words.streamQualityTitle
    return StreamQuickSettingsState(
        title: titleOverride ?? defaultTitle,
        videoSectionTitle: words.videoSectionTitle,
        audioSectionTitle: words.audioSectionTitle,
        doneTitle: words.done,
        resetTitle: resetTitle,
        canReset: canReset,
        isLiveSession: isLiveSession,
        isSatellite: isSatellite,
        autoSummary: StreamSettingsFormatting.resolvedAutoSummary(display: display, words: words),
        scopeFooter: isLiveSession ? words.thisSessionScope : nil,
        saveForGameTitle: (isLiveSession && canSaveForGame) ? words.saveVideoForThisGame : nil,
        saveForPcTitle: isLiveSession ? words.saveVideoForThisPc : nil,
        canSaveSession: isLiveSession && hasLiveOverrides,
        soundStrategyLocked: soundStrategyLocked,
        soundStrategyLockedNote: soundStrategyLocked ? words.soundStrategyLockedNote : nil,
        bitrateExplanation: bitInfo.explanation,
        bitrateGuideTitle: words.bitrateGuideTitle,
        bitrateGuideRows: StreamSettingsFormatting.bitrateGuideTiers(words: words),
        savedLegacyBitrateLabel: bitInfo.savedLegacy,
        labels: makeQuickSettingsLabels(words: words),
        options: makeQuickSettingsOptions(gate: gate, words: words),
        badges: buildKnobBadges(sparse: sparseOverrides, inherited: inherited, words: words),
        current: current
    )
}

private func makeQuickSettingsLabels(words: L10n) -> QuickSettingsLabels {
    QuickSettingsLabels(
        resolution: words.resolutionLabel,
        frameRate: words.frameRateLabel,
        hdr: words.hdrLabel,
        bitrate: words.bitrateLabel,
        pacing: words.framePacingLabel,
        codec: words.codecLabel,
        color: words.colorLabel,
        audio: words.soundFormatLabel,
        soundStrategy: words.soundCaptureLabel,
        displayStrategy: words.displayStrategyLabel,
        sessionMode: words.sessionModeLabel,
        virtualDisplay: words.virtualDisplay,
        protocolKey: words.protocolKey
    )
}

private func makeQuickSettingsOptions(gate: StreamCapabilityGate, words: L10n) -> QuickSettingsOptions {
    QuickSettingsOptions(
        resolutions: quickResolutionOptions(words: words),
        frameRates: quickFrameRateOptions(allowed: gate.allowedFrameRates, words: words),
        hdrModes: quickHdrOptions(allowed: gate.allowedHdrModes, words: words),
        bitrates: quickBitrateOptions(words: words),
        pacingModes: quickPacingOptions(words: words),
        codecs: quickCodecOptions(allowed: gate.allowedCodecs, words: words),
        colorModes: quickColorOptions(allowed: gate.allowedColorModes),
        audioModes: quickAudioOptions(words: words),
        soundStrategies: quickSoundStrategyOptions(words: words),
        displayStrategies: quickDisplayStrategyOptions(words: words),
        sessionModes: quickSessionModeOptions(words: words),
        protocols: quickProtocolOptions(words: words)
    )
}

private func resolveBitrateGuidance(
    current: StreamQuickSettings,
    display: ScreenDisplayMetrics,
    isSatellite: Bool,
    words: L10n
) -> (explanation: String, savedLegacy: String?) {
    let dim = current.resolution.dimensions ?? (display.widthPx, display.heightPx)
    let fps = current.frameRate.fps ?? display.maxFps
    let hdrOn = current.hdr == .on || (current.hdr == .auto && display.supportsHdr10Display)
    let autoRange = SatelliteAutoBitrateRange.estimate(width: dim.0, height: dim.1, fps: fps, hdr10: hdrOn)
    let savedLegacy: String? = if let explicit = current.bitrateMbps, StreamBitratePreset.isSavedLegacyMbps(explicit) {
        words.bitrateSavedLabel(explicit)
    } else {
        nil
    }
    let explanation = StreamSettingsFormatting.bitrateExplanation(
        preset: current.bitrate,
        explicitMbps: current.bitrateMbps,
        isSatellite: isSatellite,
        autoRange: autoRange,
        words: words
    )
    return (explanation, savedLegacy)
}

private func quickSettingsCanReset(
    current: StreamQuickSettings,
    sparse: SparseStreamSettings?,
    isLiveSession: Bool,
    hasLive: Bool
) -> Bool {
    if let sparse {
        return !sparse.isEmpty
    }
    if isLiveSession {
        return hasLive
    }
    return current != .defaults
}

private func quickProtocolOptions(words: L10n) -> [QuickSettingOption<HostProtocolKind?>] {
    [
        QuickSettingOption(value: nil, title: words.moonlightAuto),
        QuickSettingOption(value: .satellite, title: words.setupSatellite),
        QuickSettingOption(value: .moonlight, title: words.moonlight)
    ]
}

private func buildKnobBadges(
    sparse: SparseStreamSettings?,
    inherited: StreamQuickSettings?,
    words: L10n
) -> [StreamSettingKnob: StreamKnobBadgeState] {
    guard let sparse else { return [:] }
    var out: [StreamSettingKnob: StreamKnobBadgeState] = [:]
    let base = inherited ?? .defaults
    for knob in StreamSettingKnob.allCases {
        if sparse.isCustomized(knob) {
            out[knob] = StreamKnobBadgeState(text: words.customBadge, isCustom: true, tint: DishTheme.primary)
        } else {
            let inheritedValue = StreamSettingsFormatting.valueLabel(for: knob, in: base, words: words)
            out[knob] = StreamKnobBadgeState(
                text: words.defaultWithInherited(inheritedValue),
                isCustom: false,
                tint: DishTheme.muted
            )
        }
    }
    return out
}

private func quickResolutionOptions(words: L10n) -> [QuickSettingOption<StreamResolutionPreset>] {
    StreamResolutionPreset.allCases.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.resolutionLabel($0, words: words))
    }
}

private func quickFrameRateOptions(
    allowed: [StreamFrameRatePreset],
    words: L10n
) -> [QuickSettingOption<StreamFrameRatePreset>] {
    allowed.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.frameRateLabel($0, words: words))
    }
}

private func quickHdrOptions(
    allowed: [StreamHdrPreset],
    words: L10n
) -> [QuickSettingOption<StreamHdrPreset>] {
    allowed.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.hdrLabel($0, words: words))
    }
}

private func quickBitrateOptions(words: L10n) -> [QuickSettingOption<StreamBitratePreset>] {
    StreamBitratePreset.allCases.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.bitrateLabel($0, words: words))
    }
}

private func quickPacingOptions(words: L10n) -> [QuickSettingOption<StreamPacingMode>] {
    StreamPacingMode.allCases.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.pacingLabel($0, words: words))
    }
}

private func quickCodecOptions(
    allowed: [StreamCodecPreset],
    words: L10n
) -> [QuickSettingOption<StreamCodecPreset>] {
    allowed.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.codecLabel($0, words: words))
    }
}

private func quickColorOptions(allowed: [StreamColorPreset]) -> [QuickSettingOption<StreamColorPreset>] {
    allowed.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.colorLabel($0))
    }
}

private func quickAudioOptions(words: L10n) -> [QuickSettingOption<StreamAudioPreset>] {
    StreamAudioPreset.selectableCases.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.audioLabel($0, words: words))
    }
}

private func quickSoundStrategyOptions(words: L10n) -> [QuickSettingOption<StreamSoundStrategyPreset>] {
    StreamSoundStrategyPreset.allCases.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.soundStrategyLabel($0, words: words))
    }
}

private func quickDisplayStrategyOptions(words: L10n) -> [QuickSettingOption<StreamDisplayStrategyPreset>] {
    StreamDisplayStrategyPreset.allCases.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.displayStrategyLabel($0, words: words))
    }
}

private func quickSessionModeOptions(words: L10n) -> [QuickSettingOption<StreamSessionModePreset>] {
    StreamSessionModePreset.allCases.map {
        QuickSettingOption(value: $0, title: StreamSettingsFormatting.sessionModeLabel($0, words: words))
    }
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
    let videoWidth: Int
    let videoHeight: Int
    let keyChips: [DesktopKeyChipState]
}

func desktopOverlayState(
    touchStyle: DesktopTouchStyle,
    videoWidth: Int = 0,
    videoHeight: Int = 0,
    words: L10n = .app
) -> DesktopOverlayState {
    DesktopOverlayState(
        touchStyle: touchStyle,
        touchStyleLabel: words.touchStyleLabel,
        trackpadTitle: words.trackpadStyle,
        directTouchTitle: words.directTouchStyle,
        keyboardTitle: words.keyboardLabel,
        doneTitle: words.done,
        isDirectTouch: touchStyle == .directTouch,
        videoWidth: videoWidth,
        videoHeight: videoHeight,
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
