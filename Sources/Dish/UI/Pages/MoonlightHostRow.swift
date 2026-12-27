// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// The app a host's session starts, shared by every pad on the host.
struct MoonlightAppPicker: View {
    let state: AppPickerState
    let pick: @MainActor (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Picker(state.label, selection: Binding(get: { state.selection }, set: { pick($0) })) {
                ForEach(state.options) { Text($0.title).tag($0.id) }
            }
            .pickerStyle(.menu)
            .font(DishFont.body)
            .foregroundStyle(DishTheme.onSurface)
            if let note = state.note {
                Text(note).font(DishFont.caption).foregroundStyle(DishTheme.muted)
            }
        }
    }
}

/// The PIN the other way round from a satellite's: the dish minted it, the
/// user types it into the host's own page, and the card waits on that. It
/// goes when the host paired or refused; Cancel ends the exchange with
/// nothing written, and New code mints another.
struct MoonlightPinCard: View {
    let state: MoonlightPinCardState
    let cancel: @MainActor () -> Void
    let newCode: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            Text(state.title).font(DishFont.headline).foregroundStyle(DishTheme.onSurface)
            Text(state.prompt).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            HStack(spacing: DishSpace.s4) {
                ForEach(Array(state.cells.enumerated()), id: \.offset) { _, cell in
                    Text(cell)
                        .font(DishFont.largeTitle)
                        .monospacedDigit()
                        .foregroundStyle(DishTheme.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DishSpace.s4)
                        .background(DishTheme.surfaceDim, in: RoundedRectangle(cornerRadius: DishSize.rowGlyphCorner, style: .continuous))
                }
            }
            .accessibilityElement(children: .combine)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DishSpace.s4) {
                    waitingStatus
                    Spacer(minLength: DishSpace.s2)
                    pinButtons
                }
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    waitingStatus
                    pinButtons
                }
            }
        }
        .padding(.vertical, DishSpace.s2)
    }

    private var waitingStatus: some View {
        HStack(spacing: DishSpace.s4) {
            ProgressView()
            Text(state.waiting).font(DishFont.detail).foregroundStyle(DishTheme.muted)
        }
    }

    private var pinButtons: some View {
        HStack(spacing: DishSpace.s4) {
            Button(state.cancel, action: cancel)
                .buttonStyle(.bordered)
                .font(DishFont.detail)
            Button(state.newCode, action: newCode)
                .buttonStyle(.bordered)
                .font(DishFont.detail)
        }
    }
}
