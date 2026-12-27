// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// Fluid D-88 hardware-focused controller card (`controller-card.json`):
/// 26 pt continuous corners, 0.5 pt hairline border, hardware readiness status
/// ONLY (`Connected`, `Can't be read`, `Not connected`), 2 hardware facts
/// (`Supports` monochrome SF Symbol strip + `Binding` finite-first readout),
/// and a hardware/navigation-only action bar (`Bind` or `Open binding`, zero
/// play buttons, collapsing cleanly on `C13` and unbound `C15`).
struct ControllerCardView: View, Equatable {
    let state: ControllerCardState
    var selected = false
    var showsDisclosure = true
    let open: @MainActor (Page) -> Void
    let act: @MainActor (ControllerAction) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var unbindAsked = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state == rhs.state && lhs.selected == rhs.selected && lhs.showsDisclosure == rhs.showsDisclosure
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            cardInfo
            if let action = state.action {
                Button { open(action.page) } label: {
                    Label(action.title, systemImage: action.symbol)
                }
                .buttonStyle(DishCardActionStyle(emphasis: action.emphasis))
                .padding(.top, DishSpace.s4)
            }
        }
        .padding(DishSpace.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
        )
        .modifier(CardContextMenu(state: state.actions, perform: performMenu))
        .modifier(ControllerCardUnbindModifier(unbind: state.unbind, isPresented: $unbindAsked) {
            act(.unbind(slotId: state.id))
        })
    }

    private var cardBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                .fill(DishTheme.surface)
            RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                .fill(DishTheme.primaryFill)
                .opacity(layerOpacity(shown: selected))
        }
    }

    @ViewBuilder private var cardInfo: some View {
        if let page = state.page {
            Button { open(page) } label: {
                infoContent(showsDisclosure: showsDisclosure)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.card)
        } else {
            infoContent(showsDisclosure: false)
        }
    }

    private func infoContent(showsDisclosure: Bool) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            headerContent(showsDisclosure: showsDisclosure)
            statusLabel
            ControllerHardwareFactsStrip(facts: state.facts)
                .equatable()
        }
    }

    private func headerContent(showsDisclosure: Bool) -> some View {
        HStack(alignment: .top, spacing: DishSpace.s6) {
            RowGlyph(symbol: state.symbol)
            headerTextAndBattery
            if showsDisclosure {
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                    .padding(.top, DishSpace.s2)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var headerTextAndBattery: some View {
        if state.battery == nil {
            nameAndDetail
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                nameAndDetail
                batteryBadge(trailing: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .center, spacing: DishSpace.s4) {
                nameAndDetail
                    .frame(maxWidth: .infinity, alignment: .leading)
                batteryBadge(trailing: true)
                    .fixedSize()
            }
        }
    }

    private var nameAndDetail: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(state.name)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Text(state.detail)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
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

    private func performMenu(_ action: ControllerAction) {
        switch action {
        case let .open(slotId):
            open(.controller(id: slotId))
        case let .openBinding(slotId):
            open(.editBinding(controllerId: slotId, preselectedPcId: nil))
        case let .unbind(slotId):
            handleUnbind(slotId)
        case .openGamepad, .openSurface, .bind, .unbindIdle, .reconnect, .findPC:
            act(action)
        }
    }

    private func handleUnbind(_ slotId: String) {
        guard let control = state.unbind else {
            act(.unbind(slotId: slotId))
            return
        }
        if control.isStreaming {
            unbindAsked = true
        } else {
            act(.unbindIdle(slotId: slotId, control: control))
        }
    }
}

private struct ControllerCardUnbindModifier: ViewModifier {
    let unbind: UnbindControlState?
    @Binding var isPresented: Bool
    let confirm: @MainActor () -> Void

    func body(content: Content) -> some View {
        if let unbind {
            content
                .confirmationDialog(unbind.confirmTitle, isPresented: $isPresented, titleVisibility: .visible) {
                    Button(unbind.confirmButton, role: .destructive, action: confirm)
                    Button(unbind.cancelButton, role: .cancel) {}
                } message: {
                    Text(unbind.confirmMessage)
                }
                .sensoryFeedback(.warning, trigger: isPresented) { _, shown in shown }
        } else {
            content
        }
    }
}

/// 2 hardware facts (`Supports` monochrome capability glyphs + `Binding` finite-first readout).
private struct ControllerHardwareFactsStrip: View, Equatable {
    let facts: ControllerCardFacts

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            supportsCell
            bindingCell
        }
    }

    private var supportsCell: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            Text(facts.supportsLabel)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
            if facts.capabilities.isEmpty {
                Text(facts.fallbackSupportsText)
                    .font(DishFont.subheadline)
                    .foregroundStyle(DishTheme.muted)
            } else {
                HStack(spacing: DishSpace.s4) {
                    ForEach(facts.capabilities) { cap in
                        Image(systemName: cap.symbol)
                            .font(DishFont.subheadline)
                            .foregroundStyle(DishTheme.muted)
                            .frame(width: DishSize.capabilityGlyph, height: DishSize.capabilityGlyph)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(facts.supportsAccessibilityLabel))
    }

    private var bindingCell: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(facts.bindingLabel)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
            HStack(spacing: DishSpace.s3) {
                if let mark = facts.bindingMark {
                    StatusMarkView(mark: mark)
                }
                Text(facts.bindingValue)
                    .font(DishFont.subheadline)
                    .foregroundStyle(facts.bindingColor)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// C0 empty controller card.
struct EmptyControllerCardView: View, Equatable {
    let state: EmptyControllerCardState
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
