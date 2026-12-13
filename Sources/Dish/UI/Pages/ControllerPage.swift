// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// What the controller page does: immediate hardware settings, rename,
/// Configure binding (pushes BindingEditorPage), and D-71 Unbind.
struct ControllerActions {
    let act: @MainActor (ControllerAction) -> Void
    let setFeature: @MainActor (SlotSwitch, Bool) -> Void
    let setEmulateAs: @MainActor (EmulatedPad) -> Void
    let setHostEmulateAs: @MainActor (Int?) -> Void
    let openDeadZones: @MainActor () -> Void
    let openBindingEditor: @MainActor () -> Void
    let setTrackpads: @MainActor (TouchpadPick) -> Void
    let rename: @MainActor (String) -> Void
    let unbindIdle: @MainActor (UnbindControlState) -> Void

    @MainActor static let preview = ControllerActions(
        act: { _ in },
        setFeature: { _, _ in },
        setEmulateAs: { _ in },
        setHostEmulateAs: { _ in },
        openDeadZones: {},
        openBindingEditor: {},
        setTrackpads: { _ in },
        rename: { _ in },
        unbindIdle: { _ in }
    )
}

/// Controllers › a controller (C1, D-70, D-71): live header with Rename,
/// Binding summary + Configure binding (M-2 editor), immediate hardware switches,
/// F1–F3 capability matrix, Dead zones, Telemetry, Controller DB record, and
/// D-71 streaming confirmation / idle Undo toast Unbind.
struct ControllerPage: View {
    let id: String

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        controllerBody
            .onAppear { model.pageAppeared(.controller) }
            .onDisappear { model.pageDisappeared(.controller) }
    }

    private var controllerBody: some View {
        ControllerPageBody(
            state: controllerPageState(
                controllers: model.controllersFacts.controllers,
                paired: model.connectionsFacts.paired,
                apply: model.controllersFacts.apply,
                pads: model.diagnosticsFacts.snapshot.pads,
                port: model.controllersFacts.port,
                forwarding: model.forwardingFacts,
                strings: model.controllerDbFacts.strings,
                id: id
            ),
            actions: ControllerActions(
                act: ControllerActionRouter(model: model, navigation: navigation).perform,
                setFeature: setFeature,
                setEmulateAs: setEmulateAs,
                setHostEmulateAs: setHostEmulateAs,
                openDeadZones: openDeadZones,
                openBindingEditor: openBindingEditor,
                setTrackpads: setTrackpads,
                rename: rename,
                unbindIdle: unbindIdle
            )
        )
    }

    private func setFeature(_ feature: SlotSwitch, _ enabled: Bool) {
        model.setControllerFeature(slotId: id, feature, enabled: enabled)
    }

    private func setEmulateAs(_ pad: EmulatedPad) {
        model.setEmulatedType(slotId: id, pad)
    }

    private func setHostEmulateAs(_ type: Int?) {
        model.setMoonlightEmulatedType(slotId: id, type)
    }

    private func openDeadZones() {
        navigation.send(.push(.deadZones(id: id)))
    }

    private func openBindingEditor() {
        navigation.send(.push(.bindingEditor(id: id)))
    }

    private func setTrackpads(_ pick: TouchpadPick) {
        model.setTrackpadPick(slotId: id, pick)
    }

    private func rename(_ name: String) {
        model.setControllerName(name, for: id)
    }

    private func unbindIdle(_ control: UnbindControlState) {
        model.unbind(slotId: id)
        navigation.showToast(ToastMessage(
            message: control.toastMessage,
            actionTitle: control.undoTitle,
            undoSlotId: id,
            undoConnectionId: control.previousConnectionId
        ))
    }
}

struct ControllerPageBody: View {
    let state: ControllerPageState
    let actions: ControllerActions

    var body: some View {
        List {
            switch state.content {
            case let .pad(pad):
                ControllerPadSections(state: pad, actions: actions)
            case let .gone(message):
                ContentUnavailableView(state.title, systemImage: "gamecontroller", description: Text(message))
                    .listRowBackground(EmptyView())
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(DishTheme.background)
        .navigationTitle(state.title)
        .navigationSubtitle(state.subtitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ControllerPadSections: View {
    let state: ControllerPadState
    let actions: ControllerActions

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
        Section {
            ControllerConfigureBindingRow(title: state.configureBindingTitle, open: actions.openBindingEditor)
        }
        .listRowBackground(DishTheme.surface)
        ControllerBindingSection(state: state.binding, apply: state.apply, updating: state.updating, bind: bind, findPC: findPC)
        ControllerEmulateSection(state: state.emulate, setEmulateAs: actions.setEmulateAs, setHostEmulateAs: actions.setHostEmulateAs)
        if let functions = state.functions {
            ControllerFunctionsSection(
                state: functions,
                footnote: state.footnote,
                setFeature: actions.setFeature,
                setTrackpads: actions.setTrackpads
            )
        } else {
            Section {} footer: {
                Text(state.footnote).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
        }
        ControllerCapabilitiesSection(title: state.capabilitiesTitle, rows: state.capabilities)
        if let deadZones = state.deadZones {
            ControllerDeadZonesSection(title: deadZones, open: actions.openDeadZones)
        }
        if let telemetry = state.telemetry {
            ControllerTelemetrySection(state: telemetry)
        }
        if let record = state.record {
            ControllerRecordSection(state: record)
        }
        if let unbindControl = state.unbindControl {
            ControllerUnbindSection(
                control: unbindControl,
                unbindStreamingConfirmed: { actions.act(.unbind(slotId: state.id)) },
                unbindIdleWithUndo: { actions.unbindIdle(unbindControl) }
            )
        }
    }

    private func beginRename(_ currentName: String) {
        renameDraft = currentName
        renaming = true
    }

    private func bind(_ connectionId: String) {
        actions.act(.bind(slotId: state.id, connectionId: connectionId))
    }

    private func findPC() {
        actions.act(.findPC)
    }
}

#Preview("DualSense, bound") {
    let features = SlotSwitch.allCases.map { ControllerFeatureFact(feature: $0, enabled: $0 != .lightbar) }
    let pad = ControllerFact(
        id: "pad",
        name: "DualSense",
        link: .usbC,
        batteryPercent: 84,
        destination: DestinationFact(name: "Living Room PC", health: .online),
        family: .dualSense,
        emulateAs: .dualSense,
        features: features
    )
    let apply = ApplyFact(slotId: "pad", connectionId: "lr", progress: .done)
    NavigationStack {
        ControllerPageBody(state: controllerPageState(controllers: [pad], apply: apply, id: "pad"), actions: .preview)
    }
}
