// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Unified Custom connection sheet (D-83, D-68, D-80): Satellite + Moonlight host
/// transport picker, unified `host[:port]` field (IPv4, DNS/mDNS, bracketed IPv6),
/// collapsed Advanced UDP port for Satellite, and Connect above the keyboard.
struct AddByAddressSheet: View {
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(DiagnosticsStore.self) private var diagnosticsStore
    @Environment(NavigationStore.self) private var navigation
    private let editingConnectionId: String?
    private let prefillPin: String
    @State private var transport: CustomConnectionTransport
    @State private var draft: String
    @State private var udpPortDraft: String
    @State private var rejected = false

    init(prefill: CustomConnectionPrefill = CustomConnectionPrefill()) {
        editingConnectionId = prefill.editingConnectionId
        prefillPin = prefill.pin
        _transport = State(initialValue: prefill.transport)
        _draft = State(initialValue: prefill.address)
        _udpPortDraft = State(initialValue: prefill.udpPort)
    }

    var body: some View {
        let state = addByAddressSheetState(
            transport: transport,
            draft: draft,
            udpPortDraft: udpPortDraft,
            rejected: rejected,
            added: connectionsStore.connectionsFacts.addedByAddress,
            addedMoonlight: connectionsStore.connectionsFacts.addedMoonlightByAddress,
            isEditing: editingConnectionId != nil
        )
        AddByAddressSheetBody(
            state: state,
            transport: $transport,
            draft: $draft,
            udpPortDraft: $udpPortDraft,
            connect: connect,
            cancel: cancel
        )
        .onAppear { diagnosticsStore.pageAppeared(.addByAddress) }
        .onDisappear { diagnosticsStore.pageDisappeared(.addByAddress) }
        .onChange(of: transport) { _, _ in switchTransport() }
        .onChange(of: draft) { _, _ in clearRejection() }
        .onChange(of: udpPortDraft) { _, _ in clearRejection() }
        .onChange(of: state.completed) { _, completed in dismissIfCompleted(completed) }
    }

    private func connect() {
        if let editId = editingConnectionId {
            saveEditedAddress(editId)
            return
        }
        let accepted = switch transport {
        case .auto: connectionsStore.probeAndConnectHost(address: draft, udpPort: udpPortDraft, prefillPin: prefillPin)
        case .satellite: connectionsStore.addByAddress(draft, udpPort: udpPortDraft, prefillPin: prefillPin)
        case .moonlight: connectionsStore.connectCustomMoonlight(draft)
        }
        rejected = !accepted
    }

    private func saveEditedAddress(_ editId: String) {
        guard let nextId = connectionsStore.updateConnectionAddress(id: editId, address: draft, udpPort: udpPortDraft) else {
            rejected = true
            return
        }
        navigation.send(.closeSheet)
        if nextId != editId {
            navigation.send(.rebindConnectionId(from: editId, to: nextId))
        }
    }

    private func switchTransport() {
        rejected = false
        connectionsStore.cancelCustomConnection()
    }

    private func clearRejection() {
        rejected = false
    }

    private func dismissIfCompleted(_ completed: Bool) {
        if completed {
            navigation.send(.addByAddressCompleted)
        }
    }

    private func cancel() {
        connectionsStore.cancelCustomConnection()
        navigation.send(.closeSheet)
    }
}

struct AddByAddressSheetBody: View {
    private enum Field {
        case host
        case udpPort
    }

    let state: AddByAddressSheetState
    @Binding var transport: CustomConnectionTransport
    @Binding var draft: String
    @Binding var udpPortDraft: String
    let connect: @MainActor () -> Void
    let cancel: @MainActor () -> Void

    @State private var advancedExpanded = false
    @FocusState private var focusedField: Field?

    var body: some View {
        NavigationStack {
            List {
                if state.showsTransportPicker {
                    Section {
                        Picker(state.transportLabel, selection: $transport) {
                            ForEach(state.transportOptions) { option in
                                Text(option.title).tag(option.transport)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    TextField(state.placeholder, text: $draft)
                        .font(DishFont.mono)
                        .foregroundStyle(DishTheme.onSurface)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($focusedField, equals: .host)
                        .onSubmit(connect)
                    if state.showsUdpAdvanced {
                        DisclosureGroup(state.advancedTitle, isExpanded: $advancedExpanded) {
                            LabeledContent(state.udpPortTitle) {
                                TextField(state.udpPortPlaceholder, text: $udpPortDraft)
                                    .font(DishFont.mono)
                                    .multilineTextAlignment(.trailing)
                                    .keyboardType(.numberPad)
                                    .focused($focusedField, equals: .udpPort)
                            }
                        }
                        .foregroundStyle(DishTheme.onSurface)
                    }
                } header: {
                    Text(state.prompt).font(DishFont.detail).textCase(nil)
                } footer: {
                    AddressNotes(footnote: state.footnote, error: state.error)
                }
                .listRowBackground(DishTheme.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .frame(maxWidth: DishSize.sheetMaxWidth)
            .frame(maxWidth: .infinity)
            .background(DishTheme.background)
            .navigationTitle(state.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(state.cancel, action: cancel)
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: connect) {
                        if state.connecting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(state.connect)
                        }
                    }
                    .disabled(!state.connectEnabled)
                    .accessibilityLabel(Text(state.connect))
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(state.done, action: dismissKeyboard)
                }
            }
        }
    }

    private func dismissKeyboard() {
        focusedField = nil
    }
}

private struct AddressNotes: View {
    let footnote: String
    let error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Text(footnote).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            if let error {
                Text(error).font(DishFont.detail).foregroundStyle(DishTheme.error)
            }
        }
    }
}

#Preview("Empty") {
    @Previewable @State var transport = CustomConnectionTransport.satellite
    @Previewable @State var draft = ""
    @Previewable @State var udpPort = ""
    AddByAddressSheetBody(
        state: addByAddressSheetState(transport: transport, draft: draft, udpPortDraft: udpPort, rejected: false, added: nil),
        transport: $transport,
        draft: $draft,
        udpPortDraft: $udpPort,
        connect: {},
        cancel: {}
    )
}
