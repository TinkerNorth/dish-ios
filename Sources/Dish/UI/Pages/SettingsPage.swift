// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// What the Settings rows do: each one an intent or a navigation event.
struct SettingsActions {
    let editDeviceName: @MainActor () -> Void
    let openGuide: @MainActor () -> Void
    let openHelp: @MainActor () -> Void
    let openDiagnostics: @MainActor () -> Void
    let openSupport: @MainActor () -> Void
    let openLicenses: @MainActor () -> Void
    let open: @MainActor (URL?) -> Void
    let setKeepScreenOn: @MainActor (Bool) -> Void
    let setDimAfter: @MainActor (DimDelay) -> Void
    let setAppearance: @MainActor (Appearance) -> Void
    let setForwarded: @MainActor (ForwardedFeature, Bool) -> Void
    let setLightBar: @MainActor (LightbarMode) -> Void
    let setSteamControllers: @MainActor (Bool) -> Void
    let setControllerDbChecks: @MainActor (Bool) -> Void
    let checkControllerDbNow: @MainActor () -> Void
    let setCrashReports: @MainActor (Bool) -> Void
    var updateGlobalStream: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void = { _ in }
    var resetGlobalStream: @MainActor () -> Void = {}
    var setTelemetryMode: @MainActor (TelemetryHudMode) -> Void = { _ in }
}

/// The canonical 9-section Settings tab (D-72).
struct SettingsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.appVersion) private var appVersion
    @Environment(\.openURL) private var openURL
    @Environment(\.settingsURL) private var settingsURL
    @Environment(\.windowFacts) private var window

    var body: some View {
        SettingsPageBody(
            state: settingsPageState(
                preferences: model.preferencesFacts,
                forwarding: model.forwardingFacts,
                steamBluetooth: model.steamBluetoothFacts,
                controllerDb: model.controllerDbFacts.status,
                globalStream: model.globalStreamDefaults,
                displayMetrics: model.displayMetrics,
                telemetryMode: model.telemetryHudMode,
                settingsURL: settingsURL,
                appVersion: appVersion
            ),
            titleDisplayMode: rootTitleDisplayMode(compactHeight: window.isCompactHeight),
            scrollToTopToken: navigation.scrollToTopToken(for: .settings),
            actions: SettingsActions(
                editDeviceName: editDeviceName,
                openGuide: openGuide,
                openHelp: { push(.help) },
                openDiagnostics: { push(.diagnostics) },
                openSupport: { push(.support) },
                openLicenses: { push(.licenses) },
                open: open,
                setKeepScreenOn: model.setKeepScreenOn,
                setDimAfter: model.setDimAfter,
                setAppearance: model.setAppearance,
                setForwarded: setForwarded,
                setLightBar: model.setLightbarMode,
                setSteamControllers: model.setSteamControllersOverBluetooth,
                setControllerDbChecks: model.setControllerDbChecks,
                checkControllerDbNow: model.checkControllerDbNow,
                setCrashReports: model.setCrashReportingEnabled,
                updateGlobalStream: model.updateGlobalStreamSettings,
                resetGlobalStream: model.resetGlobalStreamSettings,
                setTelemetryMode: model.setTelemetryHudMode
            )
        )
    }

    private func setForwarded(_ feature: ForwardedFeature, _ on: Bool) {
        switch feature {
        case .motion: model.setMotionForwarded(on)
        case .rumble: model.setRumbleForwarded(on)
        case .touchpad: model.setTouchpadForwarded(on)
        }
    }

    private func editDeviceName() {
        navigation.send(.push(.deviceName))
    }

    private func openGuide() {
        navigation.send(.openSetup(.guide))
    }

    private func push(_ page: Page) {
        navigation.send(.push(page))
    }

    private func open(_ url: URL?) {
        guard let url else { return }
        openURL(url)
    }
}

/// Canonical 9-section order (D-72):
/// 1 This device, 2 Appearance, 3 Forwarded features, 4 Power and screen,
/// 5 Platform and input, 6 Updates and controller database, 7 Setup and help,
/// 8 Diagnostics and support, 9 About and Support Dish (Support Dish LAST).
struct SettingsPageBody: View {
    let state: SettingsPageState
    var titleDisplayMode: NavigationBarItem.TitleDisplayMode = .large
    var scrollToTopToken = 0
    let actions: SettingsActions

    var body: some View {
        ScrollViewReader { proxy in
            List {
                DeviceSection(state: state.device, edit: actions.editDeviceName)
                    .id(ScrollTopAnchor.top)
                AppearanceSection(state: state.appearance, select: actions.setAppearance)
                ForwardedFeaturesSection(state: state.features, actions: actions)
                StreamingSection(state: state.streaming, actions: actions)
                StreamDefaultsSection(
                    state: state.streamDefaults,
                    updateStream: actions.updateGlobalStream,
                    resetStream: actions.resetGlobalStream,
                    setTelemetry: actions.setTelemetryMode
                )
                SteamControllersSection(state: state.steamControllers, set: actions.setSteamControllers, open: actions.open)
                ControllerDbSection(state: state.controllerDb, set: actions.setControllerDbChecks, checkNow: actions.checkControllerDbNow)
                SetupHelpSection(state: state.help, actions: actions)
                DiagnosticsSupportSection(
                    state: state.diagnosticsSupport,
                    openDiagnostics: actions.openDiagnostics,
                    setCrashReports: actions.setCrashReports
                )
                AboutSection(state: state.about, actions: actions)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .onChange(of: scrollToTopToken) { _, _ in
                withAnimation { proxy.scrollTo(ScrollTopAnchor.top, anchor: .top) }
            }
        }
        .readingColumn()
        .navigationTitle(state.title)
        .navigationBarTitleDisplayMode(titleDisplayMode)
    }
}

#Preview("Settings") {
    let preferences = PreferencesFacts(deviceName: "", keepScreenOn: true, dimAfter: .twentySeconds, appearance: .system)
    NavigationStack {
        SettingsPageBody(
            state: settingsPageState(preferences: preferences, appVersion: "1.1.0"),
            actions: SettingsActions(
                editDeviceName: {},
                openGuide: {},
                openHelp: {},
                openDiagnostics: {},
                openSupport: {},
                openLicenses: {},
                open: { _ in },
                setKeepScreenOn: { _ in },
                setDimAfter: { _ in },
                setAppearance: { _ in },
                setForwarded: { _, _ in },
                setLightBar: { _ in },
                setSteamControllers: { _ in },
                setControllerDbChecks: { _ in },
                checkControllerDbNow: {},
                setCrashReports: { _ in }
            )
        )
    }
}
