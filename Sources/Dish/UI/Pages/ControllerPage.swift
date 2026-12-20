// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// What the unified single-page `ControllerPage` does: destination/emulation draft
/// apply & discard (`M-2`, `D-82`), immediate `This controller` hardware switches,
/// inline Moonlight host actions, `+ Add a PC`, rename, `N-14` dirty guard, and `D-71` unbind.
struct ControllerActions {
    let act: @MainActor (ControllerAction) -> Void
    let selectDestination: @MainActor (String) -> Void
    let selectEmulateAs: @MainActor (EmulatedPad) -> Void
    let selectHostEmulateAs: @MainActor (Int?) -> Void
    let applyDraft: @MainActor () -> Void
    let discardDraft: @MainActor () -> Void
    let requestLeave: @MainActor () -> Void
    let cancelApply: @MainActor () -> Void
    let onApplyDone: @MainActor (String) -> Void
    let customConnection: @MainActor () -> Void
    let pickMoonlightApp: @MainActor (String, String) -> Void
    let performMoonlight: @MainActor (MoonlightRowAction, String) -> Void
    let cancelMoonlightPairing: @MainActor (String) -> Void
    let newMoonlightCode: @MainActor (String) -> Void
    let setFeature: @MainActor (SlotSwitch, Bool) -> Void
    let setTrackpads: @MainActor (TouchpadPick) -> Void
    let openDeadZones: @MainActor () -> Void
    let openBench: @MainActor () -> Void
    let rename: @MainActor (String) -> Void
    let unbindConfirmed: @MainActor () -> Void
    let unbindIdle: @MainActor (UnbindControlState) -> Void

    @MainActor static let preview = ControllerActions(
        act: { _ in },
        selectDestination: { _ in },
        selectEmulateAs: { _ in },
        selectHostEmulateAs: { _ in },
        applyDraft: {},
        discardDraft: {},
        requestLeave: {},
        cancelApply: {},
        onApplyDone: { _ in },
        customConnection: {},
        pickMoonlightApp: { _, _ in },
        performMoonlight: { _, _ in },
        cancelMoonlightPairing: { _ in },
        newMoonlightCode: { _ in },
        setFeature: { _, _ in },
        setTrackpads: { _ in },
        openDeadZones: {},
        openBench: {},
        rename: { _ in },
        unbindConfirmed: {},
        unbindIdle: { _ in }
    )
}

/// Unified single-page Controller & Binding screen (C1, M-2, D-5, D-70, D-71, D-82, N-14).
struct ControllerPage: View {
    let id: String

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window
    @State private var draftInitializedForId: String?
    @State private var draftDestinationId: String?
    @State private var draftEmulateAs: EmulatedPad = .xboxWireless
    @State private var draftHostEmulateType: Int?
    @State private var userEditedDraft = false
    @State private var selectionPickCount = 0

    var body: some View {
        let pageState = currentPageState
        ControllerPageBody(
            state: pageState,
            actions: pageActions,
            showsBackGuardButton: showsControllerBackGuard(pageState.shouldGuardLeave, tab: navigation.state.tab, window: window),
            useLiveLatency: true,
            liveTelemetry: { ControllerLiveTelemetryObserver(slotId: id) }
        )
        .sensoryFeedback(.selection, trigger: selectionPickCount)
        .onAppear { appeared() }
        .onDisappear { model.pageDisappeared(.controller) }
        .onChange(of: id) { oldId, _ in idChanged(from: oldId) }
        .onChange(of: pageState.shouldGuardLeave, initial: true) { _, dirty in
            navigation.setControllerDirty(id, isDirty: dirty)
        }
    }

    private var currentPageState: ControllerPageState {
        controllerPageState(
            controllers: model.controllersFacts.controllers,
            paired: model.pairedConnectionsWithoutLatency,
            apply: model.controllersFacts.apply,
            port: model.controllersFacts.port,
            forwarding: model.forwardingFacts,
            strings: model.controllerDbFacts.strings,
            moonlight: model.moonlightFacts,
            id: id,
            draftDestinationId: draftDestinationId,
            draftEmulateAs: draftEmulateAs,
            draftHostEmulateType: draftHostEmulateType,
            hasDraftOverride: draftInitializedForId == id,
            userEditedDraft: userEditedDraft,
            rememberedEmulations: model.rememberedEmulations(slotId: id),
            now: model.clockNow
        )
    }

    private var pageActions: ControllerActions {
        ControllerActions(
            act: ControllerActionRouter(model: model, navigation: navigation).perform,
            selectDestination: selectDestination,
            selectEmulateAs: selectEmulateAs,
            selectHostEmulateAs: selectHostEmulateAs,
            applyDraft: applyDraft,
            discardDraft: seedDraft,
            requestLeave: requestLeave,
            cancelApply: cancelApply,
            onApplyDone: onApplyDone,
            customConnection: customConnection,
            pickMoonlightApp: pickMoonlightApp,
            performMoonlight: performMoonlight,
            cancelMoonlightPairing: cancelMoonlightPairing,
            newMoonlightCode: newMoonlightCode,
            setFeature: setFeature,
            setTrackpads: setTrackpads,
            openDeadZones: openDeadZones,
            openBench: openBench,
            rename: rename,
            unbindConfirmed: unbindConfirmed,
            unbindIdle: unbindIdle
        )
    }

    private func appeared() {
        model.pageAppeared(.controller)
        seedDraftIfNeeded()
        navigation.setControllerDirty(id, isDirty: currentPageState.shouldGuardLeave)
    }

    private func idChanged(from oldId: String) {
        navigation.setControllerDirty(oldId, isDirty: false)
        seedDraft()
    }

    private func seedDraftIfNeeded() {
        guard draftInitializedForId != id else { return }
        seedDraft()
    }

    private func seedDraft() {
        let seed = model.unifiedBindingDraftSeed(slotId: id)
        draftInitializedForId = id
        draftDestinationId = seed.destinationId
        draftEmulateAs = seed.emulateAs
        draftHostEmulateType = seed.hostEmulateType
        userEditedDraft = false
    }

    private func selectDestination(_ pcId: String) {
        let baseline = model.unifiedBindingDraftSeed(slotId: id)
        draftDestinationId = pcId
        userEditedDraft = true
        selectionPickCount += 1
        if let remembered = model.rememberedEmulation(slotId: id, connectionId: pcId) {
            draftEmulateAs = remembered
        }
        draftHostEmulateType = pcId == baseline.destinationId ? baseline.hostEmulateType : nil
    }

    private func selectEmulateAs(_ pad: EmulatedPad) {
        draftEmulateAs = pad
        userEditedDraft = true
        selectionPickCount += 1
    }

    private func selectHostEmulateAs(_ type: Int?) {
        draftHostEmulateType = type
        userEditedDraft = true
        selectionPickCount += 1
    }

    private func applyDraft() {
        guard let connectionId = draftDestinationId else { return }
        model.applyBindingDraft(
            slotId: id,
            connectionId: connectionId,
            emulateAs: draftEmulateAs,
            hostEmulateType: draftHostEmulateType
        )
    }

    private func requestLeave() {
        navigation.send(.pop)
    }

    private func cancelApply() {
        model.dismissApply()
    }

    private func onApplyDone(_ toast: String) {
        seedDraft()
        model.dismissApply()
        navigation.showToast(ToastMessage(message: toast))
    }

    private func customConnection() {
        navigation.send(.openSheet(.addByAddress))
    }

    private func pickMoonlightApp(_ hostId: String, _ appId: String) {
        model.pickMoonlightApp(hostId, appId: appId)
    }

    private func performMoonlight(_ action: MoonlightRowAction, _ hostId: String) {
        model.performMoonlight(action, hostId: hostId)
    }

    private func cancelMoonlightPairing(_ hostId: String) {
        model.cancelMoonlightPairing(hostId)
    }

    private func newMoonlightCode(_ hostId: String) {
        model.newMoonlightCode(hostId)
    }

    private func setFeature(_ feature: SlotSwitch, _ enabled: Bool) {
        model.setControllerFeature(slotId: id, feature, enabled: enabled)
    }

    private func setTrackpads(_ pick: TouchpadPick) {
        model.setTrackpadPick(slotId: id, pick)
    }

    private func openDeadZones() {
        navigation.send(.push(.deadZones(id: id)))
    }

    private func openBench() {
        navigation.send(.push(.bench(id: id)))
    }

    private func rename(_ name: String) {
        model.setControllerName(name, for: id)
    }

    private func unbindConfirmed() {
        model.unbind(slotId: id)
        seedDraft()
    }

    private func unbindIdle(_ control: UnbindControlState) {
        model.unbind(slotId: id)
        seedDraft()
        navigation.showToast(ToastMessage(
            message: control.toastMessage,
            actionTitle: control.undoTitle,
            undoSlotId: id,
            undoConnectionId: control.previousConnectionId
        ))
    }
}

struct ControllerPageBody<LiveTelemetry: View>: View {
    let state: ControllerPageState
    let actions: ControllerActions
    let showsBackGuardButton: Bool
    var useLiveLatency = false
    @ViewBuilder let liveTelemetry: () -> LiveTelemetry

    var body: some View {
        ZStack {
            contentList
            if let overlay = applyOverlayState {
                ApplyOverlay(title: overlay.applyingTitle, cancelTitle: overlay.cancelTitle, cancel: actions.cancelApply)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let footer = footerState {
                BindingDraftFooter(state: footer, discard: actions.discardDraft, apply: actions.applyDraft)
            }
        }
        .navigationTitle(state.title)
        .navigationSubtitle(state.subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(backButtonGuardVisible)
        .interactiveDismissDisabled(state.shouldGuardLeave)
        .toolbar {
            if backButtonGuardVisible {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: actions.requestLeave) {
                        Image(systemName: DishSymbol.back)
                    }
                }
            }
        }
        .onChange(of: appliedDoneFlag) { _, done in
            finishApplyIfDone(done)
        }
        .sensoryFeedback(.error, trigger: errorBannerTrigger) { _, banner in banner != nil }
    }

    private var backButtonGuardVisible: Bool {
        guard state.shouldGuardLeave else { return false }
        return showsBackGuardButton
    }

    private var contentList: some View {
        List {
            switch state.content {
            case let .pad(pad):
                ControllerPadSections(state: pad, actions: actions, useLiveLatency: useLiveLatency, liveTelemetry: liveTelemetry)
            case let .gone(message):
                ContentUnavailableView(state.title, systemImage: "gamecontroller", description: Text(message))
                    .listRowBackground(EmptyView())
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .readingColumn()
    }

    private var footerState: BindingDraftFooterState? {
        guard case let .pad(pad) = state.content else { return nil }
        return pad.footer
    }

    private var applyOverlayState: (applyingTitle: String, cancelTitle: String)? {
        guard case let .pad(pad) = state.content, pad.applying else { return nil }
        return (pad.applyingTitle, pad.cancelTitle)
    }

    private var appliedDoneFlag: Bool {
        guard case let .pad(pad) = state.content else { return false }
        return pad.appliedDone
    }

    private var errorBannerTrigger: String? {
        guard case let .pad(pad) = state.content else { return nil }
        return pad.errorBanner
    }

    private func finishApplyIfDone(_ done: Bool) {
        guard done, case let .pad(pad) = state.content else { return }
        actions.onApplyDone(pad.appliedToast)
    }
}

extension ControllerPageBody where LiveTelemetry == EmptyView {
    init(state: ControllerPageState, actions: ControllerActions, showsBackGuardButton: Bool = true) {
        self.init(state: state, actions: actions, showsBackGuardButton: showsBackGuardButton, liveTelemetry: { EmptyView() })
    }
}

/// Leaf observer scoping 1 Hz `diagnosticsFacts` telemetry strictly to `TELEMETRY`.
private struct ControllerLiveTelemetryObserver: View {
    let slotId: String

    @Environment(AppModel.self) private var model

    var body: some View {
        if let telemetry = telemetryState(
            forId: slotId,
            controllers: model.controllersFacts.controllers,
            readings: model.diagnosticsFacts.snapshot.pads
        ) {
            ControllerTelemetrySection(state: telemetry)
        }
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
