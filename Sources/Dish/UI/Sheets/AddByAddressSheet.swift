// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Add a PC by address (D-68, D-80): single unified `host[:port]` field (IPv4,
/// DNS/mDNS, bracketed IPv6), collapsed Advanced UDP port, toolbar Connect
/// always reachable above the keyboard, interactive keyboard dismiss, and
/// explicit `.numberPad` Done button.
struct AddByAddressSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @State private var draft = ""
    @State private var udpPortDraft = ""
    @State private var rejected = false

    var body: some View {
        AddByAddressSheetBody(
            state: addByAddressSheetState(
                draft: draft,
                udpPortDraft: udpPortDraft,
                rejected: rejected,
                added: model.connectionsFacts.addedByAddress
            ),
            draft: $draft,
            udpPortDraft: $udpPortDraft,
            connect: connect,
            cancel: cancel
        )
        .onAppear { model.pageAppeared(.addByAddress) }
        .onDisappear { model.pageDisappeared(.addByAddress) }
    }

    private func connect() {
        let accepted = model.addByAddress(draft, udpPort: udpPortDraft)
        rejected = !accepted
    }

    private func cancel() {
        navigation.send(.closeSheet)
    }
}

struct AddByAddressSheetBody: View {
    private enum Field {
        case host
        case udpPort
    }

    let state: AddByAddressSheetState
    @Binding var draft: String
    @Binding var udpPortDraft: String
    let connect: @MainActor () -> Void
    let cancel: @MainActor () -> Void

    @State private var advancedExpanded = false
    @FocusState private var focusedField: Field?

    var body: some View {
        NavigationStack {
            List {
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
    @Previewable @State var draft = ""
    @Previewable @State var udpPort = ""
    AddByAddressSheetBody(
        state: addByAddressSheetState(draft: draft, udpPortDraft: udpPort, rejected: false, added: nil),
        draft: $draft,
        udpPortDraft: $udpPort,
        connect: {},
        cancel: {}
    )
}
