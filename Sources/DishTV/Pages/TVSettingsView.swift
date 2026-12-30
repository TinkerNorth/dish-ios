// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Fourth canonical place (`Settings`, `D-97`):
/// - `This Apple TV` (`Name on your PC`)
/// - `Stream defaults` (Telemetry HUD default `Off | Compact | Full`)
/// - `Appearance` (`System` / `Light` / `Dark`)
/// - `Forwarded features` (`M-4`: Motion, Rumble, Touchpad, Light bar) & Steam BLE
/// - `Controller database updates`
/// - `Support Dish` (StoreKit 2 Universal Purchase tips)
/// - `Diagnostics`, `Help & FAQ`, `Privacy`, `About` (QR links via `TVLinkQRModal`)
package struct TVSettingsView: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(TVShellState.self) private var shell

    @State private var editingName = false
    @State private var nameDraft = ""
    @FocusState private var deviceNameFocused: Bool

    private let words = L10n.app

    package var body: some View {
        let prefs = settingsStore.preferencesFacts
        let forwarding = controllersStore.forwardingFacts
        let steam = controllersStore.steamBluetoothFacts
        let dbFacts = settingsStore.controllerDbFacts

        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s12) {
                deviceNameSection(prefs: prefs)
                streamDefaultsSection
                appearanceSection(current: prefs.appearance)
                forwardedFeaturesSection(forwarding: forwarding, steam: steam)
                controllerDbSection(dbFacts: dbFacts)
                destinationsSection
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.settings")
    }

    private func deviceNameSection(prefs: PreferencesFacts) -> some View {
        let displayedName = tvDisplayedAppleTVName(prefs.deviceName, words: words)
        return VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.thisAppleTV)
            if editingName {
                HStack(spacing: DishSpace.s5) {
                    TextField(words.appleTV, text: $nameDraft)
                        .onSubmit(saveDeviceName)
                    Button(words.save, action: saveDeviceName)
                        .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                    Button(words.cancel, action: cancelDeviceNameEdit)
                        .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                }
                #if os(tvOS)
                .onExitCommand(perform: cancelDeviceNameEdit)
                #endif
            } else {
                Button { beginEditingName(prefs.deviceName) } label: {
                    deviceNameRowLabel(displayedName)
                }
                .buttonStyle(TVRowButtonStyle())
                .focused($deviceNameFocused)
                .accessibilityIdentifier("tv.settings.deviceName")
            }
        }
        .focusSection()
    }

    private func beginEditingName(_ current: String) {
        nameDraft = current
        editingName = true
    }

    private func deviceNameRowLabel(_ displayedName: String) -> some View {
        HStack {
            Text(words.nameOnYourPC)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Spacer(minLength: 0)
            Text(displayedName)
                .font(DishFont.subheadline)
                .foregroundStyle(DishTheme.primary)
        }
    }

    private var streamDefaultsSection: some View {
        let mode = settingsStore.telemetryHudMode
        return VStack(alignment: .leading, spacing: DishSpace.s6) {
            TVSectionHeader(title: words.tvStreamDefaults)
            TVStreamSettingsGrid(
                current: settingsStore.globalStreamDefaults,
                display: settingsStore.displayMetrics,
                capabilities: settingsStore.streamCapabilityGate(for: nil),
                onUpdate: settingsStore.updateGlobalStreamSettings,
                onReset: settingsStore.resetGlobalStreamSettings
            )
            VStack(alignment: .leading, spacing: DishSpace.s3) {
                Text(words.telemetry)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                HStack(spacing: DishSpace.s4) {
                    telemetryModeButton(title: words.off, value: .off, current: mode)
                    telemetryModeButton(title: words.telemetryCompact, value: .compact, current: mode)
                    telemetryModeButton(title: words.telemetryFull, value: .full, current: mode)
                }
            }
            .focusSection()
        }
    }

    private func telemetryModeButton(title: String, value: TelemetryHudMode, current: TelemetryHudMode) -> some View {
        Button(title) { settingsStore.setTelemetryHudMode(value) }
            .buttonStyle(TVActionButtonStyle(emphasis: current == value ? .filled : .subtle, compact: true))
            .accessibilityIdentifier("tv.settings.telemetry.\(value.rawValue)")
    }

    private func appearanceSection(current: Appearance) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.appearance)
            HStack(spacing: DishSpace.s4) {
                appearanceButton(title: words.system, value: .system, current: current)
                appearanceButton(title: words.light, value: .light, current: current)
                appearanceButton(title: words.dark, value: .dark, current: current)
            }
        }
        .focusSection()
    }

    private func appearanceButton(title: String, value: Appearance, current: Appearance) -> some View {
        Button(title) { settingsStore.setAppearance(value) }
            .buttonStyle(TVActionButtonStyle(emphasis: current == value ? .filled : .subtle, compact: true))
            .accessibilityIdentifier("tv.settings.appearance.\(value.rawValue)")
    }

    private func forwardedFeaturesSection(forwarding: ForwardingFlags, steam: SteamBluetoothStatus) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.forwardedFeatures)
            toggleRow(id: "tv.settings.motion", title: words.motionRate, isOn: forwarding.motion) {
                controllersStore.setMotionForwarded(!forwarding.motion)
            }
            toggleRow(id: "tv.settings.rumble", title: words.rumbleDetail, isOn: forwarding.rumble) {
                controllersStore.setRumbleForwarded(!forwarding.rumble)
            }
            toggleRow(id: "tv.settings.touchpad", title: words.clusterTouchpad, isOn: forwarding.touchpad) {
                controllersStore.setTouchpadForwarded(!forwarding.touchpad)
            }
            toggleRow(
                id: "tv.settings.lightbar",
                title: words.lightbarDetail,
                isOn: forwarding.lightbar
            ) {
                controllersStore.setLightbarMode(forwarding.lightbar ? .off : .followGame)
            }
            toggleRow(id: "tv.settings.steamBle", title: words.steamControllers, isOn: steam != .off) {
                controllersStore.setSteamControllersOverBluetooth(steam == .off)
            }
        }
        .focusSection()
    }

    private func controllerDbSection(dbFacts: ControllerDbFacts) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.updatesAndControllerDb)
            toggleRow(
                id: "tv.settings.dbAuto",
                title: words.checkForControllerUpdatesAutomatically,
                isOn: dbFacts.status.checksEnabled
            ) {
                settingsStore.setControllerDbChecks(!dbFacts.status.checksEnabled)
            }
        }
        .focusSection()
    }

    private var destinationsSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.aboutAndSupportDish)
            navRow(id: "tv.settings.diagnostics", title: words.diagnostics, symbol: DishSymbol.diagnostics) {
                shell.settingsPath.append(.diagnostics)
            }
            navRow(id: "tv.settings.help", title: words.helpAndFaq, symbol: DishSymbol.info) {
                shell.settingsPath.append(.help)
            }
            navRow(id: "tv.settings.privacy", title: words.tvPrivacy, symbol: DishSymbol.external) {
                shell.openQR(PageLink(title: words.privacyPolicy, url: DishLinks.privacy))
            }
            navRow(id: "tv.settings.about", title: words.about, symbol: DishSymbol.info) {
                shell.settingsPath.append(.about)
            }
            navRow(id: "tv.settings.support", title: words.supportDish, symbol: DishSymbol.heart) {
                shell.settingsPath.append(.support)
            }
        }
        .focusSection()
    }

    private func toggleRow(id: String, title: String, isOn: Bool, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DishSpace.s5) {
                Text(title)
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.onSurface)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Text(isOn ? words.capabilityActive : words.off)
                    .font(DishFont.subheadline.weight(.semibold))
                    .foregroundStyle(tvToggleStatusColor(isOn))
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityIdentifier(id)
    }

    private func navRow(id: String, title: String, symbol: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DishSpace.s5) {
                Image(systemName: symbol)
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.primary)
                Text(title)
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.onSurface)
                Spacer(minLength: 0)
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityIdentifier(id)
    }

    private func saveDeviceName() {
        settingsStore.setDeviceName(nameDraft)
        editingName = false
        deviceNameFocused = true
    }

    private func cancelDeviceNameEdit() {
        editingName = false
        deviceNameFocused = true
    }
}
