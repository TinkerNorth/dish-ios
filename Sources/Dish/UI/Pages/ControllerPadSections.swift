// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

struct ControllerPadSections<LiveTelemetry: View>: View {
    let state: ControllerPadState
    let actions: ControllerActions
    var useLiveLatency = false
    @ViewBuilder let liveTelemetry: () -> LiveTelemetry

    @State private var renaming = false
    @State private var renameDraft = ""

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
        if let errorBanner = state.errorBanner {
            Section {
                ErrorBanner(
                    tone: .error,
                    title: errorBanner,
                    actionTitle: state.failedConnectionId == nil ? nil : state.tryAgainTitle,
                    action: retryFailedBind
                )
                .listRowInsets(EdgeInsets())
            }
            .listRowBackground(EmptyView())
        }
        ControllerDestinationsSection(
            bindingTitle: state.bindingTitle,
            destinationTitle: state.destinationTitle,
            destinations: state.destinations,
            updating: state.updating,
            manageConnectionsTitle: state.manageConnectionsTitle,
            customConnectionTitle: state.customConnectionTitle,
            bindingHint: state.bindingHint,
            moonlight: state.moonlightDestination,
            useLiveLatency: useLiveLatency,
            selectDestination: actions.selectDestination,
            manageConnections: manageConnections,
            customConnection: actions.customConnection,
            pickMoonlightApp: actions.pickMoonlightApp,
            performMoonlight: actions.performMoonlight,
            cancelMoonlightPairing: actions.cancelMoonlightPairing,
            newMoonlightCode: actions.newMoonlightCode
        )
        ControllerEmulateSection(
            state: state.emulate,
            selectEmulateAs: actions.selectEmulateAs,
            selectHostEmulateAs: actions.selectHostEmulateAs
        )
        ControllerCapabilitiesSection(title: state.capabilitiesTitle, rows: state.capabilities)
        if let functions = state.functions {
            ControllerFunctionsSection(
                sectionTitle: state.thisControllerTitle,
                state: functions,
                footnote: state.footnote,
                setFeature: actions.setFeature,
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
        if let unbindControl = state.unbindControl {
            ControllerUnbindSection(
                control: unbindControl,
                unbindStreamingConfirmed: actions.unbindConfirmed,
                unbindIdleWithUndo: { actions.unbindIdle(unbindControl) }
            )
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

    private func retryFailedBind() {
        actions.applyDraft()
    }

    private func manageConnections() {
        actions.act(.findPC)
    }
}
