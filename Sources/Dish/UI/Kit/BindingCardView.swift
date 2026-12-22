// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Fluid D-88 binding card (`binding-card.json`): route-first header,
/// worst-first status line, 3 live facts (`Emulate as`, `Slot`, `Rates`),
/// contextual action bar + `Edit binding`, and 3-group D-49 context menu.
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
            actionBar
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

    @ViewBuilder private var cardInfo: some View {
        if state.fix == nil {
            Button { open(state.editPage) } label: {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    headerContent
                    statusLabel
                    factsGrid
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.card)
        } else {
            Button { open(state.editPage) } label: {
                headerContent
            }
            .buttonStyle(.card)
            statusRow
            Button { open(state.editPage) } label: {
                factsGrid
                    .contentShape(Rectangle())
            }
            .buttonStyle(.card)
        }
    }

    private var headerContent: some View {
        HStack(alignment: .top, spacing: DishSpace.s6) {
            RowGlyph(symbol: state.symbol)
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
                .foregroundStyle(DishTheme.onSurface)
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

    @ViewBuilder private var statusRow: some View {
        if let fix = state.fix {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    statusLabel
                    Button(fix.title) { performFix(fix.action) }
                        .buttonStyle(DishFixButtonStyle(tint: fix.tint))
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: DishSpace.s4) {
                    statusLabel
                    Button(fix.title) { performFix(fix.action) }
                        .buttonStyle(DishFixButtonStyle(tint: fix.tint))
                        .fixedSize()
                }
            }
        } else {
            statusLabel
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

    /// 3 live facts: full-width `Emulate as` over `Slot` beside `Rates`
    /// switching via `dynamicTypeSize.isAccessibilitySize` per D-82.
    private var factsGrid: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(state.emulateLabel)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
                Text(state.emulateValue)
                    .font(DishFont.subheadline)
                    .foregroundStyle(DishTheme.onSurface)
            }
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    slotCell
                    ratesCell
                }
            } else {
                HStack(alignment: .top, spacing: DishSpace.s6) {
                    slotCell
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ratesCell
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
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

    @ViewBuilder private var actionBar: some View {
        if let primary = state.primaryAction {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: DishSpace.s4) {
                    primaryButton(primary)
                    fullEditButton
                }
            } else {
                HStack(spacing: DishSpace.s6) {
                    primaryButton(primary)
                    Button { open(state.editPage) } label: {
                        Image(systemName: DishSymbol.arrange)
                    }
                    .buttonStyle(DishCardActionStyle(emphasis: .circle))
                    .accessibilityLabel(Text(state.editTitle))
                }
            }
        } else {
            fullEditButton
        }
    }

    private func primaryButton(_ primary: BindingCardPrimaryAction) -> some View {
        Button { performPrimary(primary.action) } label: {
            Label(primary.title, systemImage: primary.symbol)
        }
        .buttonStyle(DishCardActionStyle(emphasis: primary.emphasis))
    }

    private var fullEditButton: some View {
        Button { open(state.editPage) } label: {
            Label(state.editTitle, systemImage: DishSymbol.arrange)
        }
        .buttonStyle(DishCardActionStyle(emphasis: .tonal))
    }

    private func performFix(_ action: BindingAction) {
        if case .openBinding = action {
            open(state.editPage)
        } else {
            act(action)
        }
    }

    private func performPrimary(_ action: BindingAction) {
        if case .openBinding = action {
            open(state.editPage)
        } else {
            act(action)
        }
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

/// `B0` empty binding card shown on Home when no bindings exist.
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

/// Calm `N-1` interactive readiness pill above Bindings on Home.
struct ReadinessPillView: View, Equatable {
    let state: ReadinessPillState
    let select: @MainActor (Tab) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state == rhs.state
    }

    var body: some View {
        Button { select(state.targetTab) } label: {
            HStack(spacing: DishSpace.s4) {
                if let mark = state.mark {
                    StatusMarkView(mark: mark)
                } else if let symbol = state.symbol {
                    Image(systemName: symbol)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.primary)
                }
                Text(state.title)
                    .font(DishFont.subheadline)
                    .foregroundStyle(DishTheme.onSurface)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
            }
            .padding(.horizontal, DishSpace.s6)
            .padding(.vertical, DishSpace.s4)
            .frame(minHeight: DishSize.cardActionHeight)
            .background(RoundedRectangle(cornerRadius: DishSize.selectionCorner, style: .continuous).fill(DishTheme.surface))
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.selectionCorner, style: .continuous)
                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
            )
        }
        .buttonStyle(.card)
    }
}
