// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// THIS IPHONE › Name on your PC.
struct DeviceSection: View {
    let state: DeviceSectionState
    let edit: @MainActor () -> Void

    var body: some View {
        Section {
            RowButton(action: edit) {
                SettingsLinkRow(title: state.nameTitle, value: state.name)
            }
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        } footer: {
            SettingsFooter(text: state.footer)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// STREAM DEFAULTS › Global 10-knob stream defaults + Telemetry HUD (`D-103`).
struct StreamDefaultsSection: View {
    let state: StreamDefaultsSectionState
    let updateStream: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    let resetStream: @MainActor () -> Void
    let setTelemetry: @MainActor (TelemetryHudMode) -> Void

    @State private var sheetOpen = false

    var body: some View {
        Section {
            RowButton(action: openSheet) {
                HStack(spacing: DishSpace.s6) {
                    RowGlyph(symbol: DishSymbol.quality)
                    SettingsLinkRow(title: state.qualityTitle, value: nil)
                }
            }
            Picker(state.telemetryTitle, selection: telemetryBinding) {
                ForEach(state.telemetryOptions) { Text($0.title).tag($0.value) }
            }
            .pickerStyle(.menu)
            .foregroundStyle(DishTheme.onSurface)
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        } footer: {
            SettingsFooter(text: state.autoSummary)
        }
        .listRowBackground(DishTheme.surface)
        .sheet(isPresented: $sheetOpen) {
            StreamQuickSettingsSheet(
                state: state.quickSettings,
                update: updateStream,
                reset: resetStream,
                dismiss: closeSheet
            )
        }
    }

    private var telemetryBinding: Binding<TelemetryHudMode> {
        Binding(get: { state.telemetryMode }, set: { setTelemetry($0) })
    }

    private func openSheet() {
        sheetOpen = true
    }

    private func closeSheet() {
        sheetOpen = false
    }
}

/// WHILE STREAMING › Keep screen on, Dim screen after.
struct StreamingSection: View {
    let state: StreamingSectionState
    let actions: SettingsActions

    var body: some View {
        Section {
            Toggle(state.keepScreenOnTitle, isOn: Binding(get: { state.keepScreenOn }, set: { actions.setKeepScreenOn($0) }))
            Picker(state.dimTitle, selection: Binding(get: { state.dimAfter }, set: { actions.setDimAfter($0) })) {
                ForEach(state.options) { Text($0.title).tag($0.delay) }
            }
            .pickerStyle(.navigationLink)
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        } footer: {
            SettingsFooter(text: state.footer)
        }
        .foregroundStyle(DishTheme.onSurface)
        .listRowBackground(DishTheme.surface)
    }
}

/// FORWARDED FEATURES › Motion, Rumble, Touchpad, Light bar: the global
/// switches above every controller's own.
struct ForwardedFeaturesSection: View {
    let state: ForwardedFeaturesSectionState
    let actions: SettingsActions

    var body: some View {
        Section {
            ForEach(state.rows) { row in
                Toggle(isOn: Binding(get: { row.isOn }, set: { actions.setForwarded(row.feature, $0) })) {
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(row.title)
                        Text(row.detail).font(DishFont.detail).foregroundStyle(DishTheme.muted)
                    }
                }
            }
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Picker(state.lightBarTitle, selection: Binding(get: { state.lightBar }, set: { actions.setLightBar($0) })) {
                    ForEach(state.lightBarOptions) { Text($0.title).tag($0.mode) }
                }
                .pickerStyle(.menu)
                Text(state.lightBarDetail).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        } footer: {
            SettingsFooter(text: state.footer)
        }
        .foregroundStyle(DishTheme.onSurface)
        .listRowBackground(DishTheme.surface)
    }
}

/// STEAM CONTROLLERS › Read over Bluetooth, with where they stand under it.
struct SteamControllersSection: View {
    let state: SteamControllersSectionState
    let set: @MainActor (Bool) -> Void
    let open: @MainActor (URL?) -> Void

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { state.isOn }, set: { set($0) })) {
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(state.toggleTitle)
                    Text(state.line.text).font(DishFont.detail).foregroundStyle(state.line.color)
                }
            }
            if let recoveryTitle = state.recoveryTitle {
                RowButton(action: openRecovery) {
                    Text(recoveryTitle)
                        .font(DishFont.body)
                        .foregroundStyle(DishTheme.primary)
                }
            }
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        } footer: {
            SettingsFooter(text: state.footer)
        }
        .foregroundStyle(DishTheme.onSurface)
        .listRowBackground(DishTheme.surface)
    }

    private func openRecovery() {
        open(state.settingsURL)
    }
}

/// CONTROLLER DATABASE › Check for controller updates automatically, with
/// the set in force and the last check under it, and Check now.
struct ControllerDbSection: View {
    let state: ControllerDbSectionState
    let set: @MainActor (Bool) -> Void
    let checkNow: @MainActor () -> Void

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { state.isOn }, set: { set($0) })) {
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(state.toggleTitle)
                    Text(state.line).font(DishFont.detail).foregroundStyle(DishTheme.muted)
                }
            }
            RowButton(action: checkNow) {
                Text(state.checkNow).font(DishFont.body).foregroundStyle(DishTheme.primary)
            }
            .disabled(!state.canCheckNow)
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        } footer: {
            SettingsFooter(text: state.footer)
        }
        .foregroundStyle(DishTheme.onSurface)
        .listRowBackground(DishTheme.surface)
    }
}

/// Section 7: SETUP AND HELP › Setup guide, Help & FAQ.
struct SetupHelpSection: View {
    let state: SetupHelpSectionState
    let actions: SettingsActions

    var body: some View {
        Section {
            RowButton(action: actions.openGuide) {
                HStack(spacing: DishSpace.s6) {
                    RowGlyph(symbol: state.guideSymbol)
                    SettingsLinkRow(title: state.guide, value: nil)
                }
            }
            RowButton(action: actions.openHelp) {
                HStack(spacing: DishSpace.s6) {
                    RowGlyph(symbol: state.helpSymbol)
                    SettingsLinkRow(title: state.help, value: nil)
                }
            }
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// Section 8: DIAGNOSTICS AND SUPPORT › Diagnostics, Crash reports (opt-in, default OFF).
struct DiagnosticsSupportSection: View {
    let state: DiagnosticsSupportSectionState
    let openDiagnostics: @MainActor () -> Void
    let setCrashReports: @MainActor (Bool) -> Void

    var body: some View {
        Section {
            RowButton(action: openDiagnostics) {
                HStack(spacing: DishSpace.s6) {
                    RowGlyph(symbol: state.diagnosticsSymbol)
                    SettingsLinkRow(title: state.diagnostics, value: nil)
                }
            }
            Toggle(
                state.crashReportsTitle,
                isOn: Binding(get: { state.crashReportsEnabled }, set: { setCrashReports($0) })
            )
            .foregroundStyle(DishTheme.onSurface)
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        } footer: {
            SettingsFooter(text: state.crashReportsDisclosure)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// APPEARANCE › System, Light, Dark.
struct AppearanceSection: View {
    let state: AppearanceSectionState
    let select: @MainActor (Appearance) -> Void

    var body: some View {
        Section {
            Picker(state.title, selection: Binding(get: { state.selected }, set: { select($0) })) {
                ForEach(state.options) { Text($0.title).tag($0.appearance) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// Section 9: ABOUT AND SUPPORT DISH › Version, links, licenses, and Support Dish LAST.
struct AboutSection: View {
    let state: AboutSectionState
    let actions: SettingsActions

    var body: some View {
        Section {
            LabeledContent(state.versionTitle, value: state.version)
                .foregroundStyle(DishTheme.onSurface)
            ForEach(state.links) { link in
                RowButton { actions.open(link.url) } label: { ExternalLinkRow(title: link.title) }
            }
            RowButton(action: actions.openLicenses) {
                SettingsLinkRow(title: state.licenses, value: nil)
            }
            RowButton(action: actions.openSupport) {
                HStack(spacing: DishSpace.s6) {
                    RowGlyph(symbol: state.supportSymbol, tint: DishTheme.pulse)
                    SettingsLinkRow(title: state.support, value: state.supportValue)
                }
            }
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// A row that pushes: its title, an optional value, and a chevron.
private struct SettingsLinkRow: View {
    let title: String
    let value: String?

    var body: some View {
        HStack {
            Text(title).font(DishFont.body).foregroundStyle(DishTheme.onSurface)
            Spacer()
            if let value {
                Text(value).font(DishFont.body).foregroundStyle(DishTheme.muted)
            }
            Image(systemName: DishSymbol.disclosure).font(DishFont.detail).foregroundStyle(DishTheme.muted)
        }
        .contentShape(Rectangle())
    }
}

/// A row that leaves Dish for a web page.
struct ExternalLinkRow: View {
    let title: String

    var body: some View {
        HStack {
            Text(title).font(DishFont.body).foregroundStyle(DishTheme.onSurface)
            Spacer()
            Image(systemName: DishSymbol.external).font(DishFont.detail).foregroundStyle(DishTheme.muted)
        }
        .contentShape(Rectangle())
    }
}

/// The explanation under a section.
struct SettingsFooter: View {
    let text: String

    var body: some View {
        Text(text).font(DishFont.detail).foregroundStyle(DishTheme.muted)
    }
}
