// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// The entire binding and the visible action open the same editor.
struct BindingCardView<RatesLabel: View>: View, Equatable {
    let state: BindingCardState
    let open: @MainActor (Page) -> Void
    let act: @MainActor (BindingAction) -> Void
    @ViewBuilder let liveRates: (BindingCardState) -> RatesLabel

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var unbindAsked = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state == rhs.state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            cardInfo
            fullEditButton
                .padding(.top, DishSpace.s4)
        }
        .padding(DishSpace.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
        )
        .modifier(CardContextMenu(state: state.actions, perform: performMenu))
        .confirmationDialog(state.unbind.confirmTitle, isPresented: $unbindAsked, titleVisibility: .visible) {
            Button(state.unbind.confirmButton, role: .destructive) { act(.unbind(slotId: state.id)) }
            Button(state.unbind.cancelButton, role: .cancel) {}
        } message: {
            Text(state.unbind.confirmMessage)
        }
        .sensoryFeedback(.warning, trigger: unbindAsked) { _, shown in shown }
    }

    private var cardInfo: some View {
        Button { open(state.editPage) } label: {
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                headerContent
                statusLabel
                factsGrid
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.card)
    }

    private var headerContent: some View {
        HStack(alignment: .top, spacing: DishSpace.s6) {
            RowGlyph(symbol: state.symbol, tint: state.isLiveStreaming ? DishTheme.brandGlyph : DishTheme.muted)
            headerRouteAndBattery
            Image(systemName: DishSymbol.disclosure)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
                .padding(.top, DishSpace.s2)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var headerRouteAndBattery: some View {
        if state.battery == nil {
            nameAndRoute
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                nameAndRoute
                batteryBadge(trailing: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .center, spacing: DishSpace.s4) {
                nameAndRoute
                    .frame(maxWidth: .infinity, alignment: .leading)
                batteryBadge(trailing: true)
                    .fixedSize()
            }
        }
    }

    private var nameAndRoute: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(state.name)
                .font(DishFont.headline)
                .foregroundStyle(state.detailColor)
            HStack(spacing: DishSpace.s2) {
                Image(systemName: DishSymbol.routeArrow)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
                    .accessibilityHidden(true)
                Text(state.destinationName)
                    .font(DishFont.monoDetail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
    }

    @ViewBuilder
    private func batteryBadge(trailing: Bool) -> some View {
        if let battery = state.battery {
            if trailing {
                Text(battery)
                    .font(DishFont.monoDetail)
                    .monospacedDigit()
                    .foregroundStyle(state.batteryColor)
                    .frame(minWidth: DishSize.cardBatteryColumn, alignment: .trailing)
            } else {
                Text(battery)
                    .font(DishFont.monoDetail)
                    .monospacedDigit()
                    .foregroundStyle(state.batteryColor)
            }
        }
    }

    private var statusLabel: some View {
        HStack(alignment: .firstTextBaseline, spacing: DishSpace.s4) {
            StatusMarkView(mark: state.mark)
            Text(state.statusText)
                .font(DishFont.body)
                .foregroundStyle(state.statusColor)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var factsGrid: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            if dynamicTypeSize.isAccessibilitySize {
                emulation
                slotCell
            } else {
                HStack(alignment: .top, spacing: DishSpace.s6) {
                    emulation.frame(maxWidth: .infinity, alignment: .leading)
                    slotCell.layoutPriority(1)
                }
            }
            direction(state.features.sent)
            direction(state.features.received)
            ratesCell
        }
    }

    private var emulation: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(state.emulateLabel).font(DishFont.caption).foregroundStyle(DishTheme.muted)
            Text(state.emulateValue)
                .font(DishFont.subheadline)
                .foregroundStyle(state.detailColor)
        }
        .accessibilityElement(children: .combine)
    }

    private func direction(_ row: BindingFeatureRow) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(row.title)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
                .accessibilityHidden(true)
            BindingGlyphStrip(row: row)
                .font(DishFont.subheadline)
                .foregroundStyle(state.detailColor)
        }
    }

    private var slotCell: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(state.slotLabel)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
            Text(state.slotValue)
                .font(DishFont.subheadline)
                .monospacedDigit()
                .foregroundStyle(state.slotColor)
        }
        .accessibilityElement(children: .combine)
    }

    private var ratesCell: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(state.ratesLabel)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
            if state.isLiveStreaming {
                liveRates(state)
            } else {
                Text(state.ratesValue)
                    .font(DishFont.monoDetail)
                    .monospacedDigit()
                    .foregroundStyle(DishTheme.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var fullEditButton: some View {
        Button { open(state.editPage) } label: {
            Label(state.editTitle, systemImage: DishSymbol.arrange)
        }
        .buttonStyle(DishCardActionStyle(emphasis: .tonal))
    }

    private func performMenu(_ action: BindingAction) {
        switch action {
        case .openBinding:
            open(state.editPage)
        case let .unbind(slotId):
            handleUnbind(slotId)
        case .openGamepad, .openTouchpad, .pair, .reconnect, .tryAgain, .unbindIdle:
            act(action)
        }
    }

    private func handleUnbind(_ slotId: String) {
        if state.unbind.isStreaming {
            unbindAsked = true
        } else {
            act(.unbindIdle(slotId: slotId, control: state.unbind))
        }
    }
}

/// `B0` empty binding card shown when all three Home inventories are empty.
struct EmptyBindingCardView: View, Equatable {
    let state: EmptyBindingCardState
    let add: @MainActor () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state == rhs.state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s6) {
            HStack(spacing: DishSpace.s6) {
                RowGlyph(symbol: state.symbol)
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(state.title)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.onSurface)
                    Text(state.body)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
            Button(state.addTitle, action: add)
                .buttonStyle(DishCardActionStyle(emphasis: .prominent))
        }
        .padding(DishSpace.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
        )
    }
}
