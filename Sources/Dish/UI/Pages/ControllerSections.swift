// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// The card at the head of a controller's page: its glyph, its name, and
/// its link, family and battery beside a dot.
struct ControllerStatusCard: View {
    let state: ControllerStatusState

    var body: some View {
        HStack(spacing: DishSpace.s6) {
            RowGlyph(symbol: state.symbol)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(state.title).font(DishFont.headline).foregroundStyle(DishTheme.onSurface)
                HStack(spacing: DishSpace.s3) {
                    StatusMarkView(mark: state.mark)
                    Text(state.line).font(DishFont.monoDetail).foregroundStyle(DishTheme.muted)
                }
            }
        }
        .padding(.vertical, DishSpace.s4)
        .accessibilityElement(children: .combine)
    }
}

/// Unified `Sends to` selectable destination cards + inline Moonlight controls
/// + `Manage connections` & empty `Custom connection` actions (D-82, D-83).
struct ControllerDestinationsSection: View {
    let bindingTitle: String
    let destinationTitle: String
    let destinations: [DraftDestinationOption]
    let updating: String?
    let manageConnectionsTitle: String
    let customConnectionTitle: String?
    let bindingHint: String?
    let moonlight: MoonlightDestinationDraftState?
    var useLiveLatency = false
    let selectDestination: @MainActor (String) -> Void
    let manageConnections: @MainActor () -> Void
    let customConnection: @MainActor () -> Void
    let pickMoonlightApp: @MainActor (String, String) -> Void
    let performMoonlight: @MainActor (MoonlightRowAction, String) -> Void
    let cancelMoonlightPairing: @MainActor (String) -> Void
    let newMoonlightCode: @MainActor (String) -> Void

    var body: some View {
        Section {
            ForEach(destinations) { pc in
                destinationRow(pc)
                    .listRowInsets(EdgeInsets(top: DishSpace.s2, leading: 0, bottom: DishSpace.s2, trailing: 0))
                    .listRowBackground(EmptyView())
                    .listRowSeparator(.hidden)
            }
            if let moonlight {
                MoonlightInlineDraftView(
                    state: moonlight,
                    pickApp: pickMoonlightApp,
                    perform: performMoonlight,
                    cancelPairing: cancelMoonlightPairing,
                    newCode: newMoonlightCode
                )
                .listRowBackground(DishTheme.surface)
            }
            if let updating {
                BusyRow(text: updating)
                    .listRowBackground(DishTheme.surface)
            }
            RowButton(action: manageConnections) {
                Label(manageConnectionsTitle, systemImage: RowActionSymbol.pair)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.primary)
            }
            .listRowBackground(DishTheme.surface)
            if let customConnectionTitle {
                RowButton(action: customConnection) {
                    Label(customConnectionTitle, systemImage: DishSymbol.add)
                        .font(DishFont.body)
                        .foregroundStyle(DishTheme.primary)
                }
                .listRowBackground(DishTheme.surface)
            }
        } header: {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                SectionEyebrow(title: bindingTitle, color: DishTheme.muted)
                Text(destinationTitle).font(DishFont.subheadline).foregroundStyle(DishTheme.onSurface)
            }
        } footer: {
            if let bindingHint {
                Text(bindingHint).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
        }
    }

    private func destinationRow(_ pc: DraftDestinationOption) -> some View {
        SelectableOptionRow(selected: pc.selected, disabled: !pc.selectable) {
            selectDestination(pc.id)
        } content: {
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                HStack(spacing: DishSpace.s3) {
                    StatusMarkView(mark: pc.mark)
                    Text(pc.name)
                        .font(DishFont.mono)
                        .foregroundStyle(DishTheme.onSurface)
                        .lineLimit(1)
                    Spacer(minLength: DishSpace.s2)
                    Text(pc.slotsText)
                        .font(DishFont.monoDetail)
                        .monospacedDigit()
                        .foregroundStyle(DishTheme.muted)
                }
                HStack(spacing: DishSpace.s3) {
                    Text(pc.kindLabel)
                        .font(DishFont.caption)
                        .foregroundStyle(DishTheme.muted)
                    destinationStatus(pc)
                }
                if let blocker = pc.blocker {
                    Text(blocker)
                        .font(DishFont.caption)
                        .foregroundStyle(DishTheme.warning)
                }
            }
        }
    }

    @ViewBuilder private func destinationStatus(_ pc: DraftDestinationOption) -> some View {
        if useLiveLatency {
            destinationLiveOrStaticStatus(pc)
        } else {
            staticDestinationStatus(pc)
        }
    }

    @ViewBuilder private func destinationLiveOrStaticStatus(_ pc: DraftDestinationOption) -> some View {
        if pc.showsLiveLatency {
            PcLiveOnlineStatusLabel(connectionId: pc.id, font: DishFont.detail, color: pc.statusColor)
                .lineLimit(1)
        } else {
            staticDestinationStatus(pc)
        }
    }

    private func staticDestinationStatus(_ pc: DraftDestinationOption) -> some View {
        Text(pc.statusText)
            .font(DishFont.detail)
            .foregroundStyle(pc.statusColor)
            .lineLimit(1)
    }
}

/// Inline Moonlight app picker, status, actions, and PIN prompt when a Moonlight PC
/// is selected as the destination on `ControllerPage` (D-82).
private struct MoonlightInlineDraftView: View {
    let state: MoonlightDestinationDraftState
    let pickApp: @MainActor (String, String) -> Void
    let perform: @MainActor (MoonlightRowAction, String) -> Void
    let cancelPairing: @MainActor (String) -> Void
    let newCode: @MainActor (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            if let line = state.statusLine {
                Text(line).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
            if let app = state.app {
                MoonlightAppPicker(state: app, pick: pickHostApp)
            }
            if let pin = state.pin {
                MoonlightPinCard(state: pin, cancel: cancelHostPairing, newCode: newHostCode)
            }
            if !state.actions.isEmpty {
                HStack(spacing: DishSpace.s4) {
                    ForEach(state.actions) { action in
                        Button(action.title) { perform(action.kind, state.hostId) }
                            .buttonStyle(.bordered)
                            .font(DishFont.detail)
                            .disabled(!action.enabled)
                    }
                }
            }
        }
        .padding(.vertical, DishSpace.s2)
    }

    private func pickHostApp(_ appId: String) {
        pickApp(state.hostId, appId)
    }

    private func cancelHostPairing() {
        cancelPairing(state.hostId)
    }

    private func newHostCode() {
        newCode(state.hostId)
    }
}

/// Selectable checkmark cards for `Emulate as` (Satellite or Moonlight, D-82, D-5).
struct ControllerEmulateSection: View {
    let state: ControllerEmulateState
    let selectEmulateAs: @MainActor (EmulatedPad) -> Void
    let selectHostEmulateAs: @MainActor (Int?) -> Void

    var body: some View {
        Section {
            if let hostOptions = state.hostSelectableOptions {
                ForEach(hostOptions) { option in
                    moonlightOptionRow(option)
                        .listRowInsets(EdgeInsets(top: DishSpace.s2, leading: 0, bottom: DishSpace.s2, trailing: 0))
                        .listRowBackground(EmptyView())
                        .listRowSeparator(.hidden)
                }
            } else {
                ForEach(state.selectableOptions) { option in
                    padOptionRow(option)
                        .listRowInsets(EdgeInsets(top: DishSpace.s2, leading: 0, bottom: DishSpace.s2, trailing: 0))
                        .listRowBackground(EmptyView())
                        .listRowSeparator(.hidden)
                }
            }
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        } footer: {
            if let host = state.host {
                Text(host.detail).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
        }
    }

    private func padOptionRow(_ option: DraftEmulateOption) -> some View {
        SelectableOptionRow(selected: option.selected) {
            selectEmulateAs(option.pad)
        } content: {
            HStack(spacing: DishSpace.s3) {
                Text(option.name)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.onSurface)
                if let badge = option.lastUsedBadge {
                    Chip(text: badge, tone: .primary)
                }
            }
        }
    }

    private func moonlightOptionRow(_ option: DraftMoonlightEmulateOption) -> some View {
        SelectableOptionRow(selected: option.selected) {
            selectHostEmulateAs(option.id)
        } content: {
            Text(option.label)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.onSurface)
        }
    }
}

/// Read-only `What reaches your game` flat capability chip flow (D-82):
/// visually distinct from interactive `SelectableOptionRow` cards above.
struct ControllerCapabilitiesSection: View {
    let title: String
    let rows: [CapabilityMatrixRow]

    var body: some View {
        Section {
            DishFlowLayout(horizontalSpacing: DishSpace.s3, verticalSpacing: DishSpace.s3) {
                ForEach(rows) { row in
                    CapabilityChipBadge(
                        title: row.title,
                        statusText: row.statusText,
                        detailText: row.detailText,
                        statusColor: row.statusColor,
                        fillColor: row.fillColor
                    )
                }
            }
            .padding(.vertical, DishSpace.s2)
            .listRowBackground(DishTheme.surface)
        } header: {
            SectionEyebrow(title: title, color: DishTheme.muted)
        }
    }
}

/// Something the PC is doing for the pad right now: the spinner and its word.
struct BusyRow: View {
    let text: String

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            ProgressView().controlSize(.small)
            Text(text).font(DishFont.detail).foregroundStyle(DishTheme.muted)
        }
    }
}

/// FUNCTIONS: one switch per feature the pad has, disabled when off in Settings,
/// a Steam Controller's trackpads, and why mic/speaker are absent on iOS.
struct ControllerFunctionsSection: View {
    let sectionTitle: String
    let state: ControllerFunctionsState
    let footnote: String
    let setFeature: @MainActor (SlotSwitch, Bool) -> Void
    let setTrackpads: @MainActor (TouchpadPick) -> Void

    var body: some View {
        Section {
            ForEach(state.rows) { row in
                Toggle(isOn: Binding(get: { row.isOn }, set: { setFeature(row.feature, $0) })) {
                    Label {
                        VStack(alignment: .leading, spacing: DishSpace.s1) {
                            Text(row.title).foregroundStyle(DishTheme.onSurface)
                            if let status = row.status {
                                Text(status.text)
                                    .font(DishFont.detail)
                                    .foregroundStyle(status.color)
                            }
                        }
                    } icon: {
                        Image(systemName: row.symbol).foregroundStyle(DishTheme.primary)
                    }
                }
                .tint(DishTheme.success)
                .disabled(row.disabledBySettings)
            }
            if let trackpads = state.trackpads {
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Picker(selection: Binding(get: { trackpads.selection }, set: { setTrackpads($0) })) {
                        ForEach(trackpads.options) { Text($0.title).tag($0.pick) }
                    } label: {
                        Label {
                            Text(trackpads.title).foregroundStyle(DishTheme.onSurface)
                        } icon: {
                            Image(systemName: trackpads.symbol).foregroundStyle(DishTheme.primary)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(trackpads.disabledBySettings)
                    if let reason = trackpads.disabledReason {
                        Text(reason)
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.muted)
                    }
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                SectionEyebrow(title: sectionTitle, color: DishTheme.primary)
                Text(state.title).font(DishFont.subheadline).foregroundStyle(DishTheme.muted)
            }
            .padding(.top, DishSpace.s4)
        } footer: {
            Text(footnote).font(DishFont.detail).foregroundStyle(DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// Dead zones › and Controller tests › tuning rows.
struct ControllerTuningSection: View {
    let sectionHeader: String?
    let deadZones: String?
    let benchTitle: String?
    let openDeadZones: @MainActor () -> Void
    let openBench: @MainActor () -> Void

    var body: some View {
        Section {
            if let deadZones {
                navigationRow(title: deadZones, action: openDeadZones)
            }
            if let benchTitle {
                navigationRow(title: benchTitle, action: openBench)
            }
        } header: {
            if let sectionHeader {
                SectionEyebrow(title: sectionHeader, color: DishTheme.primary)
                    .padding(.top, DishSpace.s4)
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private func navigationRow(title: String, action: @escaping @MainActor () -> Void) -> some View {
        RowButton(action: action) {
            HStack(spacing: DishSpace.s4) {
                Text(title).foregroundStyle(DishTheme.onSurface)
                Spacer()
                Image(systemName: DishSymbol.disclosure).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
        }
    }
}

/// TELEMETRY: the rates the pad's streams run at.
struct ControllerTelemetrySection: View {
    let state: ControllerTelemetryState

    var body: some View {
        Section {
            ForEach(state.rows) { row in
                LabeledContent(row.label) {
                    Text(row.value).font(DishFont.mono)
                }
                .foregroundStyle(DishTheme.onSurface)
            }
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// CONTROLLER DATABASE: the record's name and id with its verification as
/// a chip, then each known issue, its title over its body.
struct ControllerRecordSection: View {
    let state: ControllerRecordState

    var body: some View {
        Section {
            ForEach(state.lines) { line in
                LabeledContent(line.key) {
                    Text(line.value).font(DishFont.monoDetail).multilineTextAlignment(.trailing).textSelection(.enabled)
                }
                .foregroundStyle(DishTheme.onSurface)
            }
            ForEach(state.issues) { issue in
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(issue.title).font(DishFont.headline).foregroundStyle(DishTheme.warning)
                    Text(issue.body).font(DishFont.detail).foregroundStyle(DishTheme.muted)
                }
            }
        } header: {
            HStack(spacing: DishSpace.s3) {
                SectionEyebrow(title: state.title, color: DishTheme.muted)
                if let chip = state.chip {
                    Chip(text: chip.text, tone: chip.tone)
                }
            }
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// Unbind, alone at the foot of the page (D-71: streaming confirmation dialog vs
/// idle immediate unbind + Undo toast).
struct ControllerUnbindSection: View {
    let control: UnbindControlState
    let unbindStreamingConfirmed: @MainActor () -> Void
    let unbindIdleWithUndo: @MainActor () -> Void

    @State private var confirmAsked = false

    var body: some View {
        Section {
            RowButton(action: handleTap) {
                Text(control.title).font(DishFont.body).foregroundStyle(DishTheme.error)
            }
            .confirmationDialog(control.confirmTitle, isPresented: $confirmAsked, titleVisibility: .visible) {
                Button(control.confirmButton, role: .destructive, action: unbindStreamingConfirmed)
                Button(control.cancelButton, role: .cancel) {}
            } message: {
                Text(control.confirmMessage)
            }
            .sensoryFeedback(.warning, trigger: confirmAsked) { _, shown in shown }
        }
        .listRowBackground(DishTheme.surface)
    }

    private func handleTap() {
        if control.isStreaming {
            confirmAsked = true
        } else {
            unbindIdleWithUndo()
        }
    }
}
