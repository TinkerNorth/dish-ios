// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// What the dedicated `EditBindingPage` does: destination/emulation draft,
/// `Cancel`/`Discard`, `Bind`/`Apply`, `Unbind` (`D-71`), `N-14` dirty guard,
/// `Controller settings ›` link, and live play actions (`Open gamepad`/`Open touchpad`).
struct EditBindingActions {
    let openControllerSettings: @MainActor () -> Void
    let openPlay: @MainActor (PlayScreen) -> Void
    let selectDestination: @MainActor (String) -> Void
    let selectEmulateAs: @MainActor (EmulatedPad) -> Void
    let selectHostEmulateAs: @MainActor (Int?) -> Void
    let applyDraft: @MainActor () -> Void
    let cancelOrDiscard: @MainActor () -> Void
    let requestLeave: @MainActor () -> Void
    let cancelApply: @MainActor () -> Void
    let onApplyDone: @MainActor (String) -> Void
    let manageConnections: @MainActor () -> Void
    let customConnection: @MainActor () -> Void
    let pickMoonlightApp: @MainActor (String, String) -> Void
    let performMoonlight: @MainActor (MoonlightRowAction, String) -> Void
    let cancelMoonlightPairing: @MainActor (String) -> Void
    let newMoonlightCode: @MainActor (String) -> Void
    let unbindConfirmed: @MainActor () -> Void
    let unbindIdle: @MainActor (UnbindControlState) -> Void

    @MainActor static let preview = EditBindingActions(
        openControllerSettings: {},
        openPlay: { _ in },
        selectDestination: { _ in },
        selectEmulateAs: { _ in },
        selectHostEmulateAs: { _ in },
        applyDraft: {},
        cancelOrDiscard: {},
        requestLeave: {},
        cancelApply: {},
        onApplyDone: { _ in },
        manageConnections: {},
        customConnection: {},
        pickMoonlightApp: { _, _ in },
        performMoonlight: { _, _ in },
        cancelMoonlightPairing: { _ in },
        newMoonlightCode: { _ in },
        unbindConfirmed: {},
        unbindIdle: { _ in }
    )
}

/// Dedicated Draft + Apply binding screen (`Page.editBinding`, D-88):
/// strictly Destination, Emulate as, What reaches your game, live play actions,
/// and pinned Draft footer (`Cancel`/`Discard`, `Unbind`, `Bind`/`Apply`) with `N-14`.
/// Zero immediate-apply hardware toggles live here.
struct EditBindingPage: View {
    let controllerId: String
    var preselectedPcId: String?

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window
    @State private var activePreselectedPcId: String?
    @State private var draftInitializedForKey: EditBindingSeedKey?
    @State private var draftDestinationId: String?
    @State private var draftEmulateAs: EmulatedPad = .xboxWireless
    @State private var draftHostEmulateType: Int?
    @State private var userEditedDraft = false
    @State private var selectionPickCount = 0

    init(controllerId: String, preselectedPcId: String? = nil) {
        self.controllerId = controllerId
        self.preselectedPcId = preselectedPcId
        _activePreselectedPcId = State(initialValue: preselectedPcId)
    }

    var body: some View {
        let pageState = currentPageState
        EditBindingPageBody(
            state: pageState,
            actions: pageActions,
            showsBackGuardButton: showsControllerBackGuard(pageState.shouldGuardLeave, tab: navigation.state.tab, window: window),
            useLiveLatency: true
        )
        .sensoryFeedback(.selection, trigger: selectionPickCount)
        .onAppear { appeared() }
        .onDisappear { disappeared() }
        .onChange(of: seedKey) { oldKey, _ in seedKeyChanged(from: oldKey) }
        .onChange(of: pageState.shouldGuardLeave, initial: true) { _, dirty in
            navigation.setBindingDirty(controllerId, isDirty: dirty)
        }
    }

    private var seedKey: EditBindingSeedKey {
        EditBindingSeedKey(controllerId: controllerId, preselectedPcId: preselectedPcId)
    }

    private var currentPageState: EditBindingPageState {
        editBindingPageState(
            controllers: model.controllersFacts.controllers,
            paired: model.pairedConnectionsWithoutLatency,
            apply: model.controllersFacts.apply,
            port: model.controllersFacts.port,
            forwarding: model.forwardingFacts,
            moonlight: model.moonlightFacts,
            controllerId: controllerId,
            draftDestinationId: draftDestinationId,
            draftEmulateAs: draftEmulateAs,
            draftHostEmulateType: draftHostEmulateType,
            hasDraftOverride: draftInitializedForKey == seedKey,
            userEditedDraft: userEditedDraft,
            rememberedEmulations: model.rememberedEmulations(slotId: controllerId),
            now: model.clockNow
        )
    }

    private var pageActions: EditBindingActions {
        EditBindingActions(
            openControllerSettings: openControllerSettings,
            openPlay: openPlay,
            selectDestination: selectDestination,
            selectEmulateAs: selectEmulateAs,
            selectHostEmulateAs: selectHostEmulateAs,
            applyDraft: applyDraft,
            cancelOrDiscard: cancelOrDiscard,
            requestLeave: requestLeave,
            cancelApply: cancelApply,
            onApplyDone: onApplyDone,
            manageConnections: manageConnections,
            customConnection: customConnection,
            pickMoonlightApp: pickMoonlightApp,
            performMoonlight: performMoonlight,
            cancelMoonlightPairing: cancelMoonlightPairing,
            newMoonlightCode: newMoonlightCode,
            unbindConfirmed: unbindConfirmed,
            unbindIdle: unbindIdle
        )
    }

    private func appeared() {
        model.pageAppeared(.editBinding)
        seedDraftIfNeeded()
        navigation.setBindingDirty(controllerId, isDirty: currentPageState.shouldGuardLeave)
    }

    private func disappeared() {
        model.pageDisappeared(.editBinding)
        if !navigation.containsEditBinding(controllerId: controllerId) {
            navigation.setBindingDirty(controllerId, isDirty: false)
        }
    }

    private func seedKeyChanged(from oldKey: EditBindingSeedKey) {
        navigation.setBindingDirty(oldKey.controllerId, isDirty: false)
        activePreselectedPcId = preselectedPcId
        seedDraft()
    }

    private func seedDraftIfNeeded() {
        guard draftInitializedForKey != seedKey else { return }
        activePreselectedPcId = preselectedPcId
        seedDraft()
    }

    private func seedDraft() {
        let seed = model.unifiedBindingDraftSeed(slotId: controllerId, preselectedPcId: activePreselectedPcId)
        draftInitializedForKey = seedKey
        draftDestinationId = seed.destinationId
        draftEmulateAs = seed.emulateAs
        draftHostEmulateType = seed.hostEmulateType
        userEditedDraft = false
    }

    private func openControllerSettings() {
        navigation.send(.push(.controller(id: controllerId)))
    }

    private func openPlay(_ screen: PlayScreen) {
        if screen == .touchpad {
            model.aimPlay(at: controllerId)
        }
        navigation.send(.openPlay(screen))
    }

    private func selectDestination(_ pcId: String) {
        let baseline = model.unifiedBindingDraftSeed(slotId: controllerId)
        draftDestinationId = pcId
        userEditedDraft = true
        selectionPickCount += 1
        if let remembered = model.rememberedEmulation(slotId: controllerId, connectionId: pcId) {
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
            slotId: controllerId,
            connectionId: connectionId,
            emulateAs: draftEmulateAs,
            hostEmulateType: draftHostEmulateType
        )
    }

    private func cancelOrDiscard() {
        if currentPageState.shouldGuardLeave {
            seedDraft()
        } else {
            navigation.send(.pop)
        }
    }

    private func requestLeave() {
        navigation.send(.pop)
    }

    private func cancelApply() {
        model.dismissApply()
    }

    private func onApplyDone(_ toast: String) {
        activePreselectedPcId = nil
        seedDraft()
        model.dismissApply()
        navigation.showToast(ToastMessage(message: toast))
    }

    private func manageConnections() {
        navigation.send(.select(.connections))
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

    private func unbindConfirmed() {
        activePreselectedPcId = nil
        model.unbind(slotId: controllerId)
        navigation.setBindingDirty(controllerId, isDirty: false)
        seedDraft()
    }

    private func unbindIdle(_ control: UnbindControlState) {
        activePreselectedPcId = nil
        model.unbind(slotId: controllerId)
        navigation.setBindingDirty(controllerId, isDirty: false)
        seedDraft()
        navigation.showToast(ToastMessage(
            message: control.toastMessage,
            actionTitle: control.undoTitle,
            undoSlotId: controllerId,
            undoConnectionId: control.previousConnectionId
        ))
    }
}

struct EditBindingPageBody: View {
    let state: EditBindingPageState
    let actions: EditBindingActions
    var showsBackGuardButton = true
    var useLiveLatency = false

    @State private var unbindConfirmAsked = false

    var body: some View {
        ZStack {
            contentList
            if let overlay = applyOverlayState {
                ApplyOverlay(title: overlay.applyingTitle, cancelTitle: overlay.cancelTitle, cancel: actions.cancelApply)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let draft = draftState {
                BindingDraftFooter(
                    state: draft.footer,
                    discard: actions.cancelOrDiscard,
                    unbind: draft.unbindControl == nil ? nil : triggerUnbind,
                    apply: actions.applyDraft
                )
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
        .onChange(of: appliedDoneFlag) { _, done in finishApplyIfDone(done) }
        .sensoryFeedback(.error, trigger: errorBannerTrigger) { _, banner in banner != nil }
        .modifier(EditBindingUnbindDialog(
            control: draftState?.unbindControl,
            isPresented: $unbindConfirmAsked,
            confirm: actions.unbindConfirmed
        ))
    }

    private var backButtonGuardVisible: Bool {
        guard state.shouldGuardLeave else { return false }
        return showsBackGuardButton
    }

    private var draftState: EditBindingDraftState? {
        guard case let .draft(draft) = state.content else { return nil }
        return draft
    }

    private var applyOverlayState: (applyingTitle: String, cancelTitle: String)? {
        guard let draft = draftState, draft.applying else { return nil }
        return (draft.applyingTitle, draft.cancelTitle)
    }

    private var appliedDoneFlag: Bool {
        guard case let .draft(draft) = state.content else { return false }
        return draft.appliedDone
    }

    private var errorBannerTrigger: String? {
        draftState?.errorBanner
    }

    private var contentList: some View {
        List {
            switch state.content {
            case let .draft(draft):
                draftSections(draft)
            case let .gone(message):
                ContentUnavailableView(state.title, systemImage: "gamecontroller", description: Text(message))
                    .listRowBackground(EmptyView())
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .readingColumn()
    }

    @ViewBuilder
    private func draftSections(_ draft: EditBindingDraftState) -> some View {
        summarySection(draft)

        if let errorBanner = draft.errorBanner {
            errorSection(banner: errorBanner, retryTitle: draft.failedConnectionId == nil ? nil : draft.tryAgainTitle)
        }

        if let live = draft.live {
            liveSection(live)
        }

        ControllerDestinationsSection(
            bindingTitle: draft.bindingTitle,
            destinationTitle: draft.destinationTitle,
            destinations: draft.destinations,
            updating: draft.updating,
            manageConnectionsTitle: draft.manageConnectionsTitle,
            customConnectionTitle: draft.customConnectionTitle,
            bindingHint: draft.bindingHint,
            moonlight: draft.moonlightDestination,
            useLiveLatency: useLiveLatency,
            selectDestination: actions.selectDestination,
            manageConnections: actions.manageConnections,
            customConnection: actions.customConnection,
            pickMoonlightApp: actions.pickMoonlightApp,
            performMoonlight: actions.performMoonlight,
            cancelMoonlightPairing: actions.cancelMoonlightPairing,
            newMoonlightCode: actions.newMoonlightCode
        )

        ControllerEmulateSection(
            state: draft.emulate,
            selectEmulateAs: actions.selectEmulateAs,
            selectHostEmulateAs: actions.selectHostEmulateAs
        )

        ControllerCapabilitiesSection(title: draft.capabilitiesTitle, rows: draft.capabilities)
    }

    private func summarySection(_ draft: EditBindingDraftState) -> some View {
        Section {
            ControllerStatusCard(state: draft.status)
            RowButton(action: actions.openControllerSettings) {
                HStack(spacing: DishSpace.s4) {
                    Text(draft.controllerSettingsTitle).foregroundStyle(DishTheme.onSurface)
                    Spacer()
                    Image(systemName: DishSymbol.disclosure).font(DishFont.detail).foregroundStyle(DishTheme.muted)
                }
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private func errorSection(banner: String, retryTitle: String?) -> some View {
        Section {
            ErrorBanner(
                tone: .error,
                title: banner,
                actionTitle: retryTitle,
                action: actions.applyDraft
            )
            .listRowInsets(EdgeInsets())
        }
        .listRowBackground(EmptyView())
    }

    private func liveSection(_ live: EditBindingLiveState) -> some View {
        Section {
            HStack(spacing: DishSpace.s4) {
                StatusMarkView(mark: live.mark)
                Text(live.statusText)
                    .font(DishFont.body)
                    .foregroundStyle(live.statusColor)
            }
            ForEach(live.playActions) { item in
                Button { actions.openPlay(item.screen) } label: {
                    Label(item.title, systemImage: item.symbol)
                }
                .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                .listRowInsets(EdgeInsets(top: DishSpace.s2, leading: DishSpace.s6, bottom: DishSpace.s2, trailing: DishSpace.s6))
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private func triggerUnbind() {
        guard let control = draftState?.unbindControl else { return }
        if control.isStreaming {
            unbindConfirmAsked = true
        } else {
            actions.unbindIdle(control)
        }
    }

    private func finishApplyIfDone(_ done: Bool) {
        guard done, let draft = draftState else { return }
        actions.onApplyDone(draft.appliedToast)
    }
}

private struct EditBindingSeedKey: Equatable {
    let controllerId: String
    let preselectedPcId: String?
}

private struct EditBindingUnbindDialog: ViewModifier {
    let control: UnbindControlState?
    @Binding var isPresented: Bool
    let confirm: @MainActor () -> Void

    func body(content: Content) -> some View {
        if let control {
            content
                .confirmationDialog(control.confirmTitle, isPresented: $isPresented, titleVisibility: .visible) {
                    Button(control.confirmButton, role: .destructive, action: confirm)
                    Button(control.cancelButton, role: .cancel) {}
                } message: {
                    Text(control.confirmMessage)
                }
                .sensoryFeedback(.warning, trigger: isPresented) { _, shown in shown }
        } else {
            content
        }
    }
}
