// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Fluid Dish 1.0 controller card (D-62, D-63): 26 pt continuous corners,
/// 0.5 pt hairline border, ViewThatFits header and facts strip, gated action bar
/// that collapses cleanly on unsupported controllers (C15).
struct ControllerCardView: View {
    let state: ControllerCardState
    var selected = false
    var showsDisclosure = true
    let open: @MainActor (Page) -> Void
    let act: @MainActor (ControllerAction) -> Void

    @State private var unbindAsked = false

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            cardInfo
            if state.hasActionBar {
                actionBar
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
        if let page = state.page, state.fix == nil {
            Button { open(page) } label: {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    headerContent(showsDisclosure: showsDisclosure)
                    statusLabel(singleLine: false)
                    if let facts = state.facts {
                        ControllerFactsStrip(facts: facts)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.card)
        } else {
            cardHeader
            statusRow
            if let facts = state.facts {
                cardFacts(facts)
            }
        }
    }

    @ViewBuilder private var cardHeader: some View {
        if let page = state.page {
            Button { open(page) } label: {
                headerContent(showsDisclosure: showsDisclosure)
            }
            .buttonStyle(.card)
        } else {
            headerContent(showsDisclosure: false)
        }
    }

    @ViewBuilder
    private func cardFacts(_ facts: ControllerCardFacts) -> some View {
        if let page = state.page {
            Button { open(page) } label: {
                ControllerFactsStrip(facts: facts)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.card)
        } else {
            ControllerFactsStrip(facts: facts)
        }
    }

    private func headerContent(showsDisclosure: Bool) -> some View {
        HStack(alignment: .top, spacing: DishSpace.s6) {
            RowGlyph(symbol: state.symbol)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: DishSpace.s4) {
                    nameAndDetail
                    Spacer(minLength: DishSpace.s2)
                    batteryBadge(trailing: true)
                }
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    nameAndDetail
                    batteryBadge(trailing: false)
                }
            }
            if showsDisclosure {
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                    .padding(.top, DishSpace.s2)
            }
        }
        .contentShape(Rectangle())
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

    @ViewBuilder private var statusRow: some View {
        if let fix = state.fix {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DishSpace.s4) {
                    statusLabel(singleLine: true)
                    Spacer(minLength: DishSpace.s2)
                    Button(fix.title) { act(fix.action) }
                        .buttonStyle(DishFixButtonStyle(tint: fix.tint))
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    statusLabel(singleLine: false)
                    Button(fix.title) { act(fix.action) }
                        .buttonStyle(DishFixButtonStyle(tint: fix.tint))
                }
            }
        } else {
            statusLabel(singleLine: false)
        }
    }

    private func statusLabel(singleLine: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DishSpace.s4) {
            StatusMarkView(mark: state.mark)
            if singleLine {
                Text(state.statusText)
                    .font(DishFont.body)
                    .foregroundStyle(state.statusColor)
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Text(state.statusText)
                    .font(DishFont.body)
                    .foregroundStyle(state.statusColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DishSpace.s6) {
                actionControls(compactConfigure: state.primaryAction != nil)
            }
            VStack(spacing: DishSpace.s4) {
                actionControls(compactConfigure: false)
            }
        }
    }

    @ViewBuilder
    private func actionControls(compactConfigure: Bool) -> some View {
        if let primary = state.primaryAction {
            Button { trigger(primary.action) } label: {
                Label(primary.title, systemImage: primary.symbol)
            }
            .buttonStyle(DishCardActionStyle(emphasis: primary.emphasis))
        }
        if let configure = state.configure {
            if compactConfigure {
                Button { open(configure.page) } label: {
                    Image(systemName: DishSymbol.arrange)
                }
                .buttonStyle(DishCardActionStyle(emphasis: .circle))
                .accessibilityLabel(Text(configure.title))
            } else {
                Button { open(configure.page) } label: {
                    Label(configure.title, systemImage: DishSymbol.arrange)
                }
                .buttonStyle(DishCardActionStyle(emphasis: .tonal))
            }
        }
    }

    private func trigger(_ action: ControllerCardButtonAction) {
        switch action {
        case let .perform(controllerAction): act(controllerAction)
        case let .open(page): open(page)
        }
    }

    private func performMenu(_ action: ControllerAction) {
        switch action {
        case let .open(slotId):
            open(.controller(id: slotId))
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

/// Caption-over-subheadline facts strip with ViewThatFits horizontal/vertical reflow.
private struct ControllerFactsStrip: View {
    let facts: ControllerCardFacts

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(facts.destinationLabel)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
                HStack(spacing: DishSpace.s3) {
                    StatusMarkView(mark: facts.destinationMark)
                    Text(facts.destinationValue)
                        .font(facts.destinationMono ? DishFont.monoDetail : DishFont.subheadline)
                        .foregroundStyle(DishTheme.onSurface)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: DishSpace.s6) {
                    emulateCell
                    Spacer(minLength: DishSpace.s4)
                    ratesCell
                }
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    emulateCell
                    ratesCell
                }
            }
        }
    }

    private var emulateCell: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(facts.emulateLabel)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
            Text(facts.emulateValue)
                .font(DishFont.subheadline)
                .foregroundStyle(DishTheme.onSurface)
        }
    }

    @ViewBuilder private var ratesCell: some View {
        if let label = facts.ratesLabel, let value = facts.ratesValue {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(label)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
                Text(value)
                    .font(DishFont.monoDetail)
                    .monospacedDigit()
                    .foregroundStyle(DishTheme.onSurface)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// C0 empty controller card.
struct EmptyControllerCardView: View {
    let state: EmptyControllerCardState
    let add: @MainActor () -> Void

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
