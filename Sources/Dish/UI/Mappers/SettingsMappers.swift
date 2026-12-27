// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import SwiftUI

/// Section 1: THIS PHONE / THIS IPAD.
struct DeviceSectionState: Equatable {
    let title: String
    let nameTitle: String
    /// The stored name, or "iPhone" / "iPad" while there is none.
    let name: String
    let footer: String
}

/// One Dim screen after choice.
struct DimOptionState: Equatable, Identifiable {
    let delay: DimDelay
    let title: String

    var id: DimDelay {
        delay
    }
}

/// Section 4: POWER AND SCREEN.
struct StreamingSectionState: Equatable {
    let title: String
    let keepScreenOnTitle: String
    let keepScreenOn: Bool
    let dimTitle: String
    let dimAfter: DimDelay
    let options: [DimOptionState]
    let footer: String
}

/// The three global switches that are a toggle each (plus Light bar = 4 controls total).
enum ForwardedFeature: Equatable {
    case motion, rumble, touchpad
}

/// One toggle of FORWARDED FEATURES.
struct ForwardedFeatureRowState: Equatable, Identifiable {
    let feature: ForwardedFeature
    let title: String
    let detail: String
    let isOn: Bool

    var id: ForwardedFeature {
        feature
    }
}

/// One light bar choice.
struct LightBarOptionState: Equatable, Identifiable {
    let mode: LightbarMode
    let title: String

    var id: LightbarMode {
        mode
    }
}

/// Section 3: FORWARDED FEATURES (4 global controls: Motion, Rumble, Touchpad, Light bar).
struct ForwardedFeaturesSectionState: Equatable {
    let title: String
    let rows: [ForwardedFeatureRowState]
    let lightBarTitle: String
    let lightBar: LightbarMode
    let lightBarOptions: [LightBarOptionState]
    let lightBarDetail: String
    let footer: String
}

/// The line under Read over Bluetooth: where the Steam Controllers stand,
/// in the warning colour when the person has something to change.
struct SteamBluetoothLine: Equatable {
    let text: String
    let warns: Bool

    var color: Color {
        warns ? DishTheme.warning : DishTheme.muted
    }
}

/// Section 5: PLATFORM AND INPUT (Steam Controllers over Bluetooth).
struct SteamControllersSectionState: Equatable {
    let title: String
    let toggleTitle: String
    let isOn: Bool
    let line: SteamBluetoothLine
    let recoveryTitle: String?
    let settingsURL: URL?
    let footer: String
}

/// Section 7: SETUP AND HELP (Setup guide, Help & FAQ).
struct SetupHelpSectionState: Equatable {
    let title: String
    let guide: String
    let guideSymbol: String
    let help: String
    let helpSymbol: String
}

/// Section 8: DIAGNOSTICS AND SUPPORT (Diagnostics + opt-in Crash reports defaulting OFF).
struct DiagnosticsSupportSectionState: Equatable {
    let title: String
    let diagnostics: String
    let diagnosticsSymbol: String
    let crashReportsTitle: String
    let crashReportsEnabled: Bool
    let crashReportsDisclosure: String
}

/// One Appearance choice.
struct AppearanceOptionState: Equatable, Identifiable {
    let appearance: Appearance
    let title: String

    var id: Appearance {
        appearance
    }
}

/// Section 2: APPEARANCE.
struct AppearanceSectionState: Equatable {
    let title: String
    let selected: Appearance
    let options: [AppearanceOptionState]
}

/// Section 9: ABOUT AND SUPPORT DISH (Version, links, licenses, and Support Dish LAST).
struct AboutSectionState: Equatable {
    let title: String
    let versionTitle: String
    let version: String
    let links: [PageLink]
    let licenses: String
    let support: String
    /// The row's value: what Support Dish offers.
    let supportValue: String
    let supportSymbol: String
}

/// Section: STREAM DEFAULTS (`D-103` Tier 1 Global defaults + Telemetry HUD).
struct StreamDefaultsSectionState: Equatable {
    let title: String
    let qualityTitle: String
    let autoSummary: String
    let telemetryTitle: String
    let telemetryMode: TelemetryHudMode
    let telemetryOptions: [QuickSettingOption<TelemetryHudMode>]
    let quickSettings: StreamQuickSettingsState
}

/// The canonical Settings tab (`D-72`, `D-103`):
/// 1. This device, 2. Appearance, 3. Stream defaults, 4. Forwarded features,
/// 5. Power and screen, 6. Platform and input, 7. Updates and controller database,
/// 8. Setup and help, 9. Diagnostics and support, 10. About and Support Dish (LAST).
struct SettingsPageState: Equatable {
    let title: String
    let device: DeviceSectionState
    let appearance: AppearanceSectionState
    let streamDefaults: StreamDefaultsSectionState
    let features: ForwardedFeaturesSectionState
    let streaming: StreamingSectionState
    let steamControllers: SteamControllersSectionState
    let controllerDb: ControllerDbSectionState
    let help: SetupHelpSectionState
    let diagnosticsSupport: DiagnosticsSupportSectionState
    let about: AboutSectionState
}

func settingsPageState(
    preferences: PreferencesFacts,
    forwarding: ForwardingFlags = ForwardingFlags(),
    steamBluetooth: SteamBluetoothStatus = .off,
    controllerDb: ControllerDbStatus = ControllerDbFacts.none.status,
    globalStream: StreamQuickSettings = .defaults,
    displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
    telemetryMode: TelemetryHudMode = .off,
    settingsURL: URL? = nil,
    appVersion: String,
    words: L10n = .app
) -> SettingsPageState {
    SettingsPageState(
        title: words.settings,
        device: DeviceSectionState(
            title: words.thisPhone,
            nameTitle: words.nameOnYourPC,
            name: deviceNameText(preferences.deviceName, words: words),
            footer: words.deviceNameFooter
        ),
        appearance: AppearanceSectionState(
            title: words.appearance,
            selected: preferences.appearance,
            options: Appearance.allCases.map { AppearanceOptionState(appearance: $0, title: appearanceText($0, words: words)) }
        ),
        streamDefaults: streamDefaultsSection(
            globalStream: globalStream,
            displayMetrics: displayMetrics,
            telemetryMode: telemetryMode,
            words: words
        ),
        features: forwardedFeatures(forwarding, words: words),
        streaming: streamingSection(preferences, words: words),
        steamControllers: steamControllersSection(steamBluetooth, settingsURL: settingsURL, words: words),
        controllerDb: controllerDbSection(controllerDb, words: words),
        help: SetupHelpSectionState(
            title: words.setupAndHelp,
            guide: words.setupGuide,
            guideSymbol: "sparkles",
            help: words.helpAndFaq,
            helpSymbol: "questionmark.circle"
        ),
        diagnosticsSupport: DiagnosticsSupportSectionState(
            title: words.diagnosticsAndSupport,
            diagnostics: words.diagnostics,
            diagnosticsSymbol: DishSymbol.diagnostics,
            crashReportsTitle: words.crashReports,
            crashReportsEnabled: preferences.crashReportingEnabled,
            crashReportsDisclosure: words.crashReportsDisclosure
        ),
        about: aboutSection(appVersion: appVersion, words: words)
    )
}

private func streamDefaultsSection(
    globalStream: StreamQuickSettings,
    displayMetrics: ScreenDisplayMetrics,
    telemetryMode: TelemetryHudMode,
    words: L10n
) -> StreamDefaultsSectionState {
    let quick = streamQuickSettingsState(
        current: globalStream,
        display: displayMetrics,
        titleOverride: words.tvStreamDefaults,
        words: words
    )
    return StreamDefaultsSectionState(
        title: words.tvStreamDefaults,
        qualityTitle: words.streamQualityTitle,
        autoSummary: quick.autoSummary,
        telemetryTitle: words.telemetry,
        telemetryMode: telemetryMode,
        telemetryOptions: [
            QuickSettingOption(value: .off, title: words.off),
            QuickSettingOption(value: .compact, title: words.telemetryCompact),
            QuickSettingOption(value: .full, title: words.telemetryFull)
        ],
        quickSettings: quick
    )
}

private func aboutSection(appVersion: String, words: L10n) -> AboutSectionState {
    AboutSectionState(
        title: words.aboutAndSupportDish,
        versionTitle: words.version,
        version: appVersion,
        links: [
            PageLink(title: words.website, url: DishLinks.website),
            PageLink(title: words.sourceCode, url: DishLinks.source),
            PageLink(title: words.privacyPolicy, url: DishLinks.privacy)
        ],
        licenses: words.openSourceLicenses,
        support: words.supportDish,
        supportValue: words.tips,
        supportSymbol: heartSymbol
    )
}

private func forwardedFeatures(_ flags: ForwardingFlags, words: L10n) -> ForwardedFeaturesSectionState {
    ForwardedFeaturesSectionState(
        title: words.forwardedFeatures,
        rows: [
            ForwardedFeatureRowState(feature: .motion, title: words.setupMotion, detail: words.motionDetail, isOn: flags.motion),
            ForwardedFeatureRowState(feature: .rumble, title: words.carriesRumble, detail: words.rumbleDetail, isOn: flags.rumble),
            ForwardedFeatureRowState(feature: .touchpad, title: words.carriesTouchpad, detail: words.touchpadDetail, isOn: flags.touchpad)
        ],
        lightBarTitle: words.lightBar,
        lightBar: flags.lightbar ? .followGame : .off,
        lightBarOptions: LightbarMode.allCases.map { LightBarOptionState(mode: $0, title: lightbarModeText($0, words: words)) },
        lightBarDetail: words.lightbarDetail,
        footer: words.featuresFootnote
    )
}

private func steamControllersSection(
    _ status: SteamBluetoothStatus,
    settingsURL: URL?,
    words: L10n
) -> SteamControllersSectionState {
    let needsRecovery = status == .refused || status == .bluetoothOff
    return SteamControllersSectionState(
        title: words.platformAndInput,
        toggleTitle: words.readOverBluetooth,
        isOn: status != .off,
        line: steamBluetoothLine(status, words: words),
        recoveryTitle: needsRecovery ? words.openSettings : nil,
        settingsURL: needsRecovery ? settingsURL : nil,
        footer: words.steamControllersFooter
    )
}

/// Each state its own line; the ones the person can act on warn.
func steamBluetoothLine(_ status: SteamBluetoothStatus, words: L10n = .app) -> SteamBluetoothLine {
    switch status {
    case .off: SteamBluetoothLine(text: words.steamBluetoothUnused, warns: false)
    case .waiting: SteamBluetoothLine(text: words.steamBluetoothWaiting, warns: false)
    case .on: SteamBluetoothLine(text: words.steamBluetoothReading, warns: false)
    case .bluetoothOff: SteamBluetoothLine(text: words.steamBluetoothPoweredOff, warns: true)
    case .refused: SteamBluetoothLine(text: words.steamBluetoothRefused, warns: true)
    case .restricted: SteamBluetoothLine(text: words.steamBluetoothRestricted, warns: true)
    case .unsupported: SteamBluetoothLine(text: words.steamBluetoothUnsupported, warns: true)
    }
}

/// The light bar picker's option words.
func lightbarModeText(_ mode: LightbarMode, words: L10n = .app) -> String {
    switch mode {
    case .followGame: words.followGame
    case .off: words.off
    }
}

private func streamingSection(_ preferences: PreferencesFacts, words: L10n) -> StreamingSectionState {
    StreamingSectionState(
        title: words.powerAndScreen,
        keepScreenOnTitle: words.keepScreenOn,
        keepScreenOn: preferences.keepScreenOn,
        dimTitle: words.dimScreenAfter,
        dimAfter: preferences.dimAfter,
        options: DimDelay.allCases.map { DimOptionState(delay: $0, title: dimDelayText($0, words: words)) },
        footer: words.whileStreamingFooter
    )
}

/// The name Satellite sees: the stored one, or what iOS calls every iPhone/iPad.
func deviceNameText(_ stored: String, words: L10n = .app) -> String {
    stored.isEmpty ? words.iPhone : stored
}

private let secondsPerMinute = 60

func dimDelayText(_ delay: DimDelay, words: L10n = .app) -> String {
    switch delay {
    case .tenSeconds, .twentySeconds, .thirtySeconds: words.seconds(delay.rawValue)
    case .oneMinute, .twoMinutes: words.minutes(delay.rawValue / secondsPerMinute)
    case .never: words.never
    }
}

func appearanceText(_ appearance: Appearance, words: L10n = .app) -> String {
    switch appearance {
    case .system: words.system
    case .light: words.light
    case .dark: words.dark
    }
}
