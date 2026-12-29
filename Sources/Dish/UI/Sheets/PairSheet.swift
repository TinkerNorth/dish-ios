// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// What the pair sheet's controls do: a whole PIN is sent, Try again files
/// a new code, Rename changes the name the PC sees, Cancel closes the sheet.
struct PairActions {
    let submit: @MainActor (String) -> Void
    let tryAgain: @MainActor () -> Void
    let rename: @MainActor (String) -> Void
    let cancel: @MainActor () -> Void

    /// Controls that do nothing, for a preview.
    @MainActor static let preview = PairActions(submit: { _ in }, tryAgain: {}, rename: { _ in }, cancel: {})
}

/// B5, Pair with a PC (D-68, D-80): Path A (typed PIN) and Path B (operator
/// approval code) stacked in portrait/tablet (capped at `sheetMaxWidth`) or
/// side-by-side (`Path A | Path B`) in `CompactHeight && WidthClass >= MediumWidth`.
struct PairSheet: View {
    let serverId: String

    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window
    @State private var typed = ""

    var body: some View {
        let state = pairSheetState(
            pairing: connectionsStore.openPairing,
            moonlightPairing: connectionsStore.openMoonlightPairing,
            serverId: serverId,
            deviceName: settingsStore.preferencesFacts.deviceName,
            typed: typed
        )
        let feedback = pairSheetFeedback(
            state,
            pairing: connectionsStore.openPairing,
            serverId: serverId,
            paired: connectionsStore.pairedConnectionsWithoutLatency
        )
        PairSheetBody(
            state: state,
            endedCancelTitle: L10n.app.cancel,
            sideBySide: pairUsesSideBySide(window),
            autoFocusPin: pairAutoFocusesPin(window),
            typed: $typed,
            actions: PairActions(submit: submit, tryAgain: tryAgain, rename: rename, cancel: cancel)
        )
        .sensoryFeedback(.error, trigger: feedback.errorKey) { _, error in error != nil }
        .sensoryFeedback(.success, trigger: feedback.paired) { _, paired in paired }
    }

    private func submit(_ pin: String) {
        connectionsStore.submitPin(serverId, pin: pin)
    }

    private func tryAgain() {
        connectionsStore.newCode(serverId)
    }

    private func rename(_ name: String) {
        connectionsStore.renameThisIPhone(serverId, to: name)
    }

    private func cancel() {
        navigation.send(.closeSheet)
    }
}

/// The sheet over its state, so a preview can draw every state.
struct PairSheetBody: View {
    let state: PairSheetState
    var endedCancelTitle: String = L10n.app.cancel
    var sideBySide = false
    var autoFocusPin = true
    @Binding var typed: String
    let actions: PairActions

    var body: some View {
        NavigationStack {
            switch state {
            case let .card(card):
                PairCard(
                    state: card,
                    sideBySide: sideBySide,
                    autoFocusPin: autoFocusPin,
                    typed: $typed,
                    actions: actions
                )
                .background(DishTheme.background)
                .navigationTitle(card.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(card.cancel, systemImage: DishSymbol.close, action: actions.cancel)
                            .keyboardShortcut(.cancelAction)
                    }
                }
            case let .moonlight(card):
                MoonlightPairSheetCard(state: card, tryAgain: actions.tryAgain)
                    .background(DishTheme.background)
                    .navigationTitle(card.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(card.cancel, systemImage: DishSymbol.close, action: actions.cancel)
                                .keyboardShortcut(.cancelAction)
                        }
                    }
            case .ended:
                DishTheme.background
                    .ignoresSafeArea()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(endedCancelTitle, systemImage: DishSymbol.close, action: actions.cancel)
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                    .onAppear(perform: actions.cancel)
            }
        }
    }
}

/// Displayed Moonlight 4-digit PIN inside `PairSheet` for Home/Connections 1-tap Pair.
private struct MoonlightPairSheetCard: View {
    let state: MoonlightPairSheetCardState
    let tryAgain: @MainActor () -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing: DishSpace.s8) {
                Text(state.prompt)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
                    .multilineTextAlignment(.center)
                if !state.cells.isEmpty {
                    HStack(spacing: DishSpace.s4) {
                        ForEach(Array(state.cells.enumerated()), id: \.offset) { _, digit in
                            Text(digit)
                                .font(DishFont.clientPin)
                                .monospacedDigit()
                                .foregroundStyle(DishTheme.primary)
                                .frame(width: DishSize.pinCell, height: DishSize.pinCell)
                                .background(RoundedRectangle(cornerRadius: DishSize.pinCellCorner, style: .continuous)
                                    .fill(DishTheme.surfaceDim))
                        }
                    }
                }
                if let waiting = state.waiting {
                    HStack(spacing: DishSpace.s3) {
                        ProgressView().controlSize(.small)
                        Text(waiting).font(DishFont.detail).foregroundStyle(DishTheme.muted)
                    }
                }
                if let webUi = state.webUiLink {
                    Button { openWebUi(webUi.url) } label: {
                        Label(webUi.title, systemImage: DishSymbol.external)
                    }
                    .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                }
                if let errorTitle = state.errorTitle {
                    VStack(spacing: DishSpace.s2) {
                        Text(errorTitle).font(DishFont.headline).foregroundStyle(DishTheme.error)
                        if let errorBody = state.errorBody {
                            Text(errorBody).font(DishFont.detail).foregroundStyle(DishTheme.muted).multilineTextAlignment(.center)
                        }
                    }
                }
                if let retry = state.retry {
                    Button(retry, action: tryAgain)
                        .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                }
            }
            .padding(DishSpace.page)
            .frame(maxWidth: DishSize.sheetMaxWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private func openWebUi(_ url: URL?) {
        guard let url else { return }
        openURL(url)
    }
}

/// The card: Path A (typed PIN + notes) and Path B (request card + rename),
/// stacked or side-by-side in phone landscape, with interactive keyboard
/// dismissal and an explicit `.numberPad` Done toolbar button.
private struct PairCard: View {
    let state: PairCardState
    let sideBySide: Bool
    let autoFocusPin: Bool
    @Binding var typed: String
    let actions: PairActions

    @FocusState private var pinFocused: Bool

    var body: some View {
        ScrollView {
            contentLayout
                .padding(DishSpace.page)
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(state.done, action: dismissKeyboard)
            }
        }
        .onAppear(perform: applyInitialFocus)
        .onChange(of: typed) { _, raw in typedChanged(raw) }
        .onChange(of: state.pinError) { _, error in rejected(error) }
        .sensoryFeedback(.impact(weight: .light), trigger: typed.count) { oldCount, newCount in newCount > oldCount }
    }

    @ViewBuilder private var contentLayout: some View {
        if sideBySide {
            HStack(alignment: .top, spacing: DishSpace.s8) {
                pathAColumn
                    .frame(maxWidth: .infinity)
                Divider().overlay(DishTheme.outline)
                pathBColumn
                    .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: DishSpace.s8) {
                pathAColumn
                OrRule(word: state.orWord)
                pathBColumn
            }
            .frame(maxWidth: DishSize.sheetMaxWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private var pathAColumn: some View {
        VStack(spacing: DishSpace.s6) {
            Text(state.prompt)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.muted)
                .multilineTextAlignment(.center)
            typedPin
            PinNotes(hint: state.pinHint, error: state.pinError, submitting: state.submitting)
            if let callout = state.pinRotationCallout {
                Callout(tone: .warning, text: callout)
            }
        }
    }

    private var pathBColumn: some View {
        VStack(spacing: DishSpace.s6) {
            if let request = state.request {
                PairRequestCard(state: request, tryAgain: actions.tryAgain)
            }
            RenameRow(
                title: state.rename,
                placeholder: state.renamePlaceholder,
                name: state.deviceName,
                done: state.done,
                rename: actions.rename
            )
        }
    }

    /// The field lies over the cells at exact `DishSize.pinCell` height so
    /// taps anywhere on the cells focus cleanly.
    private var typedPin: some View {
        ZStack {
            PinCells(cells: state.cells, stroke: state.cellStroke, focusStroke: DishTheme.primary, ink: DishTheme.onSurface)
            TextField("", text: $typed)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(height: DishSize.pinCell)
                .focused($pinFocused)
                .disabled(!state.fieldEnabled)
                .labelsHidden()
                .accessibilityLabel(state.prompt)
                .accessibilityIdentifier("pair.pinField")
        }
        .frame(maxWidth: .infinity)
    }

    private func applyInitialFocus() {
        if autoFocusPin {
            pinFocused = true
        }
    }

    private func dismissKeyboard() {
        pinFocused = false
    }

    /// Only digits stay, as many as a PIN has; a whole PIN is sent at once.
    private func typedChanged(_ raw: String) {
        let digits = pinDigits(raw)
        if digits != raw {
            typed = digits
        }
        if isWholePin(digits) {
            actions.submit(digits)
        }
    }

    /// A refused PIN clears the cells for the next try.
    private func rejected(_ error: String?) {
        if error != nil {
            typed = ""
        }
    }
}

/// Where the PIN is on the PC, the spinner while one is on its way, and
/// why the last one was refused.
private struct PinNotes: View {
    let hint: String
    let error: String?
    let submitting: Bool

    var body: some View {
        VStack(spacing: DishSpace.s3) {
            HStack(spacing: DishSpace.s3) {
                if submitting {
                    ProgressView().controlSize(.small)
                }
                Text(hint).font(DishFont.monoDetail).foregroundStyle(DishTheme.muted)
            }
            if let error {
                Text(error)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.error)
                    .multilineTextAlignment(.center)
            }
        }
    }
}

/// "or" between two rules.
private struct OrRule: View {
    let word: String

    var body: some View {
        HStack(spacing: DishSpace.s6) {
            Divider().overlay(DishTheme.outline)
            Text(word).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            Divider().overlay(DishTheme.outline)
        }
    }
}

/// Accept on your PC: uses `ViewThatFits` so narrow panes and landscape 2-column
/// pairing stack the client code cleanly below the copy without crushing text.
private struct PairRequestCard: View {
    let state: PairRequestState
    let tryAgain: @MainActor () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: DishSpace.s6) {
                requestInfo
                Spacer(minLength: DishSpace.s4)
                codeText
            }
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                requestInfo
                codeText
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DishSpace.s8)
        .background(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous).fill(DishTheme.surfaceDim))
        .accessibilityElement(children: .contain)
    }

    private var requestInfo: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Text(state.title).font(DishFont.headline).foregroundStyle(DishTheme.onSurface)
            Text(state.body).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            HStack(spacing: DishSpace.s3) {
                if state.waiting {
                    ProgressView().controlSize(.small)
                }
                Text(state.status).font(DishFont.detail).foregroundStyle(state.statusColor)
            }
            if let retry = state.retry {
                Button(retry, action: tryAgain)
                    .buttonStyle(.bordered)
                    .font(DishFont.detail)
            }
        }
    }

    private var codeText: some View {
        Text(state.code)
            .font(DishFont.clientPin)
            .monospacedDigit()
            .tracking(DishSize.clientPinTracking)
            .foregroundStyle(DishTheme.primary)
            .fixedSize()
            .accessibilityIdentifier("pair.clientPin")
    }
}

/// Rename this iPhone: a link that opens the name field in place; Done
/// saves it, and the PC reads the new name.
private struct RenameRow: View {
    let title: String
    let placeholder: String
    let name: String
    let done: String
    let rename: @MainActor (String) -> Void

    @State private var renaming = false
    @State private var draft = ""

    var body: some View {
        if renaming {
            HStack(spacing: DishSpace.s4) {
                TextField(placeholder, text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(commit)
                Button(done, action: commit)
                    .buttonStyle(.borderedProminent)
            }
        } else {
            Button(title, action: begin)
                .font(DishFont.headline)
                .tint(DishTheme.primary)
        }
    }

    private func begin() {
        draft = name
        renaming = true
    }

    private func commit() {
        rename(draft)
        renaming = false
    }
}

#Preview("Waiting") {
    @Previewable @State var typed = "73"
    let server = DiscoveredServer(name: "Living Room PC", ip: "192.168.1.24", machineId: "lr")
    let attempt = PairingAttempt(clientPin: "4821", phase: .awaiting)
    PairSheetBody(
        state: pairSheetState(pairing: OpenPairing(server: server, attempt: attempt), serverId: "mid:lr", deviceName: "", typed: typed),
        typed: $typed,
        actions: .preview
    )
}

#Preview("Landscape side-by-side", traits: .landscapeLeft) {
    @Previewable @State var typed = "73"
    let server = DiscoveredServer(name: "Living Room PC", ip: "192.168.1.24", machineId: "lr")
    let attempt = PairingAttempt(clientPin: "4821", phase: .awaiting)
    PairSheetBody(
        state: pairSheetState(pairing: OpenPairing(server: server, attempt: attempt), serverId: "mid:lr", deviceName: "", typed: typed),
        sideBySide: true,
        autoFocusPin: false,
        typed: $typed,
        actions: .preview
    )
}
