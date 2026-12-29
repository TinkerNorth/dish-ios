// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Pure confirmation sheet opened by `dish://pair-relay?v=1&...` deep links
/// scanned from an Apple TV / Android TV pairing QR code (`D-97`, `D-109`).
/// Strictly non-mutating on open: the user inspects the PC name & code and
/// explicitly taps `Continue to pairing` before any network request runs.
struct CompanionPairRelaySheet: View {
    let payload: PairRelayPayload

    @Environment(NavigationStore.self) private var navigation

    private let words = L10n.app

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: DishSpace.s4) {
                        Text(payload.pin)
                            .font(DishFont.clientPin)
                            .monospacedDigit()
                            .tracking(DishSize.clientPinTracking)
                            .foregroundStyle(DishTheme.primary)
                        Text(words.pairRelayConfirmBody(payload.pin, payload.pcName))
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.onSurface)
                        if !payload.hostAddress.isEmpty {
                            Text(payload.hostAddress)
                                .font(DishFont.monoDetail)
                                .foregroundStyle(DishTheme.muted)
                        }
                    }
                    .padding(.vertical, DishSpace.s2)
                }
                .listRowBackground(DishTheme.surface)

                Section {
                    Button(words.pairRelayContinueAction, action: proceedToAddress)
                        .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                        .listRowInsets(EdgeInsets())
                }
                .listRowBackground(EmptyView())
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DishTheme.background)
            .navigationTitle(words.pairRelayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(words.cancel) { navigation.send(.closeSheet) }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func proceedToAddress() {
        let prefill = CustomConnectionPrefill(
            transport: payload.transport,
            address: payload.hostAddress,
            pin: payload.pin
        )
        navigation.send(.openSheet(.addByAddressPrefilled(prefill)))
    }
}
