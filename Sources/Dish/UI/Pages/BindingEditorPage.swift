// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Controllers › Controller › Configure binding (M-2 draft editor, D-5 per-PC
/// memory, live F1–F3 preview, ApplyOverlay, persistent ErrorBanner, N-14
/// dirty leave guard).
struct BindingEditorPage: View {
    let id: String

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation

    @State private var initialized = false
    @State private var draftDestinationId: String?
    @State private var draftEmulateAs: EmulatedPad = .xboxWireless
    @State private var rememberedEmulateAs: EmulatedPad?
    @State private var discardAsked = false
    @State private var didSubmit = false

    var body: some View {
        let state = bindingEditorPageState(
            controllers: model.controllersFacts.controllers,
            paired: model.connectionsFacts.paired,
            apply: model.controllersFacts.apply,
            forwarding: model.forwardingFacts,
            id: id,
            draftDestinationId: draftDestinationId,
            draftEmulateAs: draftEmulateAs,
            rememberedEmulateAs: rememberedEmulateAs
        )
        BindingEditorPageBody(
            state: state,
            discardAsked: $discardAsked,
            selectDestination: selectDestination,
            selectEmulateAs: { draftEmulateAs = $0 },
            applyDraft: { applyDraft(state: state) },
            cancelApply: { navigation.send(.pop) },
            requestLeave: { requestLeave(hasChanges: state.hasChanges) },
            discardLeave: { navigation.send(.pop) },
            findPC: { navigation.send(.select(.connections)) }
        )
        .onAppear { seedDraftIfNeeded() }
        .onChange(of: state.appliedDone) { _, done in
            finishIfApplied(done: done, toastMessage: state.appliedToast)
        }
    }

    private func seedDraftIfNeeded() {
        guard !initialized else { return }
        initialized = true
        let seed = model.bindingDraftSeed(slotId: id)
        draftDestinationId = seed.destinationId
        draftEmulateAs = seed.emulateAs
        if let destId = seed.destinationId {
            rememberedEmulateAs = model.rememberedEmulation(slotId: id, connectionId: destId)
        }
    }

    private func selectDestination(_ connectionId: String) {
        draftDestinationId = connectionId
        let remembered = model.rememberedEmulation(slotId: id, connectionId: connectionId)
        rememberedEmulateAs = remembered
        if let remembered {
            draftEmulateAs = remembered
        }
    }

    private func applyDraft(state: BindingEditorPageState) {
        guard let destId = draftDestinationId else { return }
        didSubmit = true
        model.applyBindingDraft(slotId: id, connectionId: destId, emulateAs: state.emulateAs)
    }

    private func requestLeave(hasChanges: Bool) {
        if hasChanges {
            discardAsked = true
        } else {
            navigation.send(.pop)
        }
    }

    private func finishIfApplied(done: Bool, toastMessage: String) {
        guard done, didSubmit else { return }
        didSubmit = false
        navigation.showToast(ToastMessage(message: toastMessage))
        navigation.send(.pop)
    }
}

struct BindingEditorPageBody: View {
    let state: BindingEditorPageState
    @Binding var discardAsked: Bool
    let selectDestination: @MainActor (String) -> Void
    let selectEmulateAs: @MainActor (EmulatedPad) -> Void
    let applyDraft: @MainActor () -> Void
    let cancelApply: @MainActor () -> Void
    let requestLeave: @MainActor () -> Void
    let discardLeave: @MainActor () -> Void
    let findPC: @MainActor () -> Void

    var body: some View {
        ZStack {
            content
            if state.applying {
                ApplyOverlay(title: state.applyingTitle, cancelTitle: state.cancelTitle, cancel: cancelApply)
            }
        }
        .background(DishTheme.background)
        .navigationTitle(state.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .interactiveDismissDisabled(state.hasChanges)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(state.cancelTitle, action: requestLeave)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(state.applyTitle, action: applyDraft)
                    .disabled(!state.canApply)
            }
        }
        .confirmationDialog(state.discardDialog.title, isPresented: $discardAsked, titleVisibility: .visible) {
            Button(state.discardDialog.discard, role: .destructive, action: discardLeave)
            Button(state.discardDialog.keepEditing, role: .cancel) {}
        } message: {
            Text(state.discardDialog.message)
        }
    }

    @ViewBuilder private var content: some View {
        if let gone = state.goneMessage {
            ContentUnavailableView(state.controllerName, systemImage: "gamecontroller", description: Text(gone))
        } else {
            List {
                if let error = state.errorBanner {
                    Section {
                        ErrorBanner(tone: .error, title: error)
                            .listRowInsets(EdgeInsets())
                    }
                    .listRowBackground(EmptyView())
                }
                destinationSection
                emulateSection
                capabilitiesSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .readingColumn()
        }
    }

    private var destinationSection: some View {
        Section {
            if state.destinations.isEmpty {
                RowButton(action: findPC) {
                    Label(state.findPCTitle, systemImage: RowActionSymbol.pair)
                        .font(DishFont.body)
                        .foregroundStyle(DishTheme.primary)
                }
            } else {
                ForEach(state.destinations) { pc in
                    RowButton { selectDestination(pc.id) } label: {
                        HStack(spacing: DishSpace.s4) {
                            Text(pc.name).font(DishFont.mono).foregroundStyle(DishTheme.onSurface)
                            Spacer()
                            if pc.selected {
                                Image(systemName: "checkmark").foregroundStyle(DishTheme.primary)
                            }
                        }
                    }
                }
            }
        } header: {
            SectionEyebrow(title: state.destinationTitle, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }

    private var emulateSection: some View {
        Section {
            Picker(state.emulateTitle, selection: Binding(get: { state.emulateAs }, set: { selectEmulateAs($0) })) {
                ForEach(state.emulateOptions) { Text($0.name).tag($0.pad) }
            }
            .pickerStyle(.menu)
            .foregroundStyle(DishTheme.onSurface)
        } header: {
            SectionEyebrow(title: state.emulateTitle, color: DishTheme.muted)
        } footer: {
            if let hint = state.rememberedHint {
                Text(hint).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private var capabilitiesSection: some View {
        Section {
            ForEach(state.capabilities) { row in
                CapabilityMatrixRowView(row: row)
            }
        } header: {
            SectionEyebrow(title: state.capabilitiesTitle, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }
}

/// Shared F1–F3 capability row used by BindingEditorPage and ControllerPage.
struct CapabilityMatrixRowView: View {
    let row: CapabilityMatrixRow

    var body: some View {
        HStack(alignment: .top, spacing: DishSpace.s4) {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(row.title)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.onSurface)
                if let detail = row.detailText {
                    Text(detail)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
            Spacer(minLength: DishSpace.s4)
            Text(row.statusText)
                .font(DishFont.detail)
                .foregroundStyle(row.statusColor)
        }
    }
}
