// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// 100% immediate-apply sections of `ControllerPage` (D-88):
/// status + rename, top Binding summary card/row (`Open binding ›` / `Bind`),
/// On-screen layout (skin + `Arrange controls`), per-controller features
/// (including symmetric `Light bar` picker), capabilities readout, tuning tools,
/// live telemetry, controller DB record, and `Forget controller` for offline pads.
struct ControllerPadSections<LiveTelemetry: View>: View {
    let state: ControllerPadState
    let actions: ControllerActions
    @ViewBuilder let liveTelemetry: () -> LiveTelemetry

    @State private var renaming = false
    @State private var renameDraft = ""
    @State private var forgetAsked = false

    var body: some View {
        Section {
            ControllerStatusCard(state: state.status)
            if let rename = state.rename {
                RowButton { beginRename(rename.currentName) } label: {
                    Label(rename.title, systemImage: DishSymbol.edit)
                        .font(DishFont.body)
                        .foregroundStyle(DishTheme.primary)
                }
                .alert(rename.title, isPresented: $renaming) {
                    TextField(rename.placeholder, text: $renameDraft)
                    Button(rename.saveTitle) { actions.rename(renameDraft) }
                    Button(rename.resetTitle, role: .destructive) { actions.rename("") }
                    Button(rename.cancelTitle, role: .cancel) {}
                }
            }
        }
        .listRowBackground(DishTheme.surface)

        ControllerBindingSummarySection(state: state.binding, openEditBinding: actions.openEditBinding)

        if let layout = state.onScreenLayout {
            ControllerOnScreenLayoutSection(
                state: layout,
                setSkin: actions.setPadSkin,
                openArrange: actions.openArrange
            )
        }

        if let functions = state.functions {
            ControllerFunctionsSection(
                sectionTitle: state.thisControllerTitle,
                state: functions,
                footnote: state.footnote,
                setFeature: actions.setFeature,
                setLightbar: actions.setLightbar,
                setTrackpads: actions.setTrackpads
            )
        } else {
            Section {
                Text(state.footnote).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            } header: {
                SectionEyebrow(title: state.thisControllerTitle, color: DishTheme.primary)
                    .padding(.top, DishSpace.s4)
            }
            .listRowBackground(DishTheme.surface)
        }

        ControllerCapabilitiesReadoutSection(state: state.hardwareCapabilities)

        if showsTuningSection {
            ControllerTuningSection(
                sectionHeader: nil,
                deadZones: state.deadZones,
                benchTitle: state.benchTitle,
                openDeadZones: actions.openDeadZones,
                openBench: actions.openBench
            )
        }

        if let telemetry = state.telemetry {
            ControllerTelemetrySection(state: telemetry)
        } else {
            liveTelemetry()
        }

        if let record = state.record {
            ControllerRecordSection(state: record)
        }

        if let forget = state.forget {
            ControllerForgetSection(state: forget, isPresented: $forgetAsked, confirm: actions.forgetController)
        }
    }

    private var showsTuningSection: Bool {
        if state.deadZones != nil {
            return true
        }
        return state.benchTitle != nil
    }

    private func beginRename(_ currentName: String) {
        renameDraft = currentName
        renaming = true
    }
}

/// Top Binding summary row on `ControllerPage` navigating directly to `EditBindingPage`.
private struct ControllerBindingSummarySection: View {
    let state: ControllerBindingSummaryState
    let openEditBinding: @MainActor (Page) -> Void

    var body: some View {
        Section {
            HStack(spacing: DishSpace.s4) {
                if let mark = state.mark {
                    StatusMarkView(mark: mark)
                }
                Text(state.statusText)
                    .font(DishFont.body)
                    .foregroundStyle(state.statusColor)
            }
            if let actionTitle = state.actionTitle {
                if state.actionProminent {
                    Button { openEditBinding(state.editPage) } label: {
                        Label(actionTitle, systemImage: DishSymbol.link)
                    }
                    .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                    .listRowInsets(EdgeInsets(top: DishSpace.s3, leading: DishSpace.s6, bottom: DishSpace.s3, trailing: DishSpace.s6))
                } else {
                    RowButton { openEditBinding(state.editPage) } label: {
                        HStack(spacing: DishSpace.s4) {
                            Label(actionTitle, systemImage: DishSymbol.arrange)
                                .foregroundStyle(DishTheme.primary)
                            Spacer()
                            Image(systemName: DishSymbol.disclosure)
                                .font(DishFont.detail)
                                .foregroundStyle(DishTheme.muted)
                        }
                    }
                }
            }
        } header: {
            SectionEyebrow(title: state.sectionTitle, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// On-screen controller ONLY section: 5-skin picker + `Arrange controls` launcher.
private struct ControllerOnScreenLayoutSection: View {
    let state: ControllerOnScreenLayoutState
    let setSkin: @MainActor (PadSkin) -> Void
    let openArrange: @MainActor () -> Void

    var body: some View {
        Section {
            Picker(selection: Binding(get: { state.selectedSkin }, set: { setSkin($0) })) {
                ForEach(state.skinOptions) { Text($0.title).tag($0.skin) }
            } label: {
                Label {
                    Text(state.skinTitle).foregroundStyle(DishTheme.onSurface)
                } icon: {
                    Image(systemName: DishSymbol.skin).foregroundStyle(DishTheme.primary)
                }
            }
            .pickerStyle(.menu)

            RowButton(action: openArrange) {
                HStack(spacing: DishSpace.s4) {
                    Label {
                        Text(state.arrangeTitle).foregroundStyle(DishTheme.onSurface)
                    } icon: {
                        Image(systemName: DishSymbol.arrange).foregroundStyle(DishTheme.primary)
                    }
                    Spacer()
                    Image(systemName: DishSymbol.disclosure)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
        } header: {
            SectionEyebrow(title: state.sectionTitle, color: DishTheme.primary)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// Read-only hardware capabilities supported on iOS for this controller.
private struct ControllerCapabilitiesReadoutSection: View {
    let state: ControllerHardwareCapabilitiesState

    var body: some View {
        Section {
            if let note = state.unsupportedNote {
                Text(note)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.error)
            } else if state.items.isEmpty {
                Text(state.fallbackText)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            } else {
                ForEach(state.items) { item in
                    Label {
                        Text(item.label).foregroundStyle(DishTheme.onSurface)
                    } icon: {
                        Image(systemName: item.symbol).foregroundStyle(DishTheme.muted)
                    }
                }
            }
        } header: {
            SectionEyebrow(title: state.sectionTitle, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// Destructive `Forget controller` row for remembered offline physical pads.
private struct ControllerForgetSection: View {
    let state: ControllerForgetState
    @Binding var isPresented: Bool
    let confirm: @MainActor () -> Void

    var body: some View {
        Section {
            RowButton { isPresented = true } label: {
                Text(state.buttonTitle)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.error)
            }
            .confirmationDialog(state.confirmTitle, isPresented: $isPresented, titleVisibility: .visible) {
                Button(state.confirmButton, role: .destructive, action: confirm)
                Button(state.cancelButton, role: .cancel) {}
            } message: {
                Text(state.confirmMessage)
            }
            .sensoryFeedback(.warning, trigger: isPresented) { _, shown in shown }
        }
        .listRowBackground(DishTheme.surface)
    }
}
