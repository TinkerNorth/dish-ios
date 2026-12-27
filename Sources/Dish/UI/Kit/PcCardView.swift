// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// Fluid Dish 1.0 PC card (D-62, D-63, D-75): 26 pt continuous corners,
/// 0.5 pt hairline border, adaptive SlotMeterView, Protocol v5 Open mouse,
/// and Forget confirmation dialog.
struct PcCardView<LiveStatus: View>: View, Equatable {
    let state: PcCardState
    var identifierPrefix = "connections.pc"
    var selected = false
    var showsDisclosure = true
    let open: @MainActor (Page) -> Void
    let act: @MainActor (ConnectionRowAction) -> Void
    @ViewBuilder let liveStatus: (PcCardState) -> LiveStatus

    @Environment(\.cardZoomNamespace) private var zoomNamespace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var forgetAsked = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state == rhs.state && lhs.identifierPrefix == rhs.identifierPrefix
            && lhs.selected == rhs.selected && lhs.showsDisclosure == rhs.showsDisclosure
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            cardInfo
            if !state.actionsBar.isEmpty {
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
        // Context menu must precede matchedTransitionSource so the zoom transition
        // container does not sit between the card's inner Button and UIContextMenuInteraction.
        .modifier(CardContextMenu(state: state.menu, perform: perform))
        .modifier(PcCardZoomSourceModifier(page: state.page, namespace: zoomNamespace))
        .modifier(PcCardForgetModifier(forget: state.forget, isPresented: $forgetAsked) {
            act(.forget(id: state.id))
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
                    statusLabel
                    slotAndPointer
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.card)
            .accessibilityIdentifier("\(identifierPrefix).\(state.id)")
        } else {
            cardHeader
            statusRow
            slotAndPointer
        }
    }

    @ViewBuilder private var slotAndPointer: some View {
        if let meter = state.slotMeter {
            SlotMeterView(state: meter)
        }
        if let label = state.pointerLabel, let value = state.pointerValue {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(label)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
                Text(value)
                    .font(DishFont.subheadline)
                    .foregroundStyle(state.pointerColor)
            }
        }
    }

    @ViewBuilder private var cardHeader: some View {
        if let page = state.page {
            Button { open(page) } label: {
                headerContent(showsDisclosure: showsDisclosure)
            }
            .buttonStyle(.card)
            .accessibilityIdentifier("\(identifierPrefix).\(state.id)")
        } else {
            headerContent(showsDisclosure: false)
        }
    }

    private func headerContent(showsDisclosure: Bool) -> some View {
        HStack(alignment: .top, spacing: DishSpace.s6) {
            RowGlyph(symbol: state.symbol)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(state.name)
                    .font(DishFont.mono)
                    .foregroundStyle(DishTheme.onSurface)
                Text(state.detail)
                    .font(DishFont.monoDetail)
                    .foregroundStyle(DishTheme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsDisclosure {
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                    .padding(.top, DishSpace.s2)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var statusRow: some View {
        if let fix = state.fix {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    statusLabel
                    Button(fix.title) { perform(fix.action) }
                        .buttonStyle(DishFixButtonStyle(tint: fix.tint))
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: DishSpace.s4) {
                    statusLabel
                    Button(fix.title) { perform(fix.action) }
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
            statusLabelText
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var statusLabelText: some View {
        if state.showsLiveLatency {
            liveStatus(state)
                .font(DishFont.body)
                .foregroundStyle(state.statusColor)
        } else {
            Text(state.statusText)
                .font(DishFont.body)
                .foregroundStyle(state.statusColor)
        }
    }

    @ViewBuilder private var actionBar: some View {
        if state.actionsBar.count <= 1 {
            actionButtons
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DishSpace.s4) {
                    actionButtons
                }
                VStack(spacing: DishSpace.s4) {
                    actionButtons
                }
            }
        }
    }

    private var actionButtons: some View {
        ForEach(state.actionsBar) { button in
            Button { perform(button.action) } label: {
                Label(button.title, systemImage: button.symbol)
            }
            .buttonStyle(DishCardActionStyle(emphasis: button.emphasis))
            .disabled(button.disabled)
            .accessibilityHint(button.accessibilityHint.map(Text.init) ?? Text(""))
        }
    }

    private func perform(_ action: ConnectionRowAction) {
        switch action {
        case let .open(id):
            open(.pcDetail(id: id))
        case .forget where state.forget != nil:
            forgetAsked = true
        default:
            act(action)
        }
    }
}

extension PcCardView where LiveStatus == Text {
    init(
        state: PcCardState,
        selected: Bool = false,
        showsDisclosure: Bool = true,
        open: @escaping @MainActor (Page) -> Void,
        act: @escaping @MainActor (ConnectionRowAction) -> Void
    ) {
        self.init(
            state: state,
            selected: selected,
            showsDisclosure: showsDisclosure,
            open: open,
            act: act,
            liveStatus: { Text($0.statusText) }
        )
    }
}

private struct PcCardZoomSourceModifier: ViewModifier {
    let page: Page?
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let page, let namespace {
            content.matchedTransitionSource(id: page, in: namespace) { config in
                config.clipShape(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous))
            }
        } else {
            content
        }
    }
}

private struct PcCardForgetModifier: ViewModifier {
    let forget: ForgetPcState?
    @Binding var isPresented: Bool
    let confirm: @MainActor () -> Void

    func body(content: Content) -> some View {
        if let forget {
            content.modifier(ForgetDialog(state: forget, isPresented: $isPresented, forget: confirm))
        } else {
            content
        }
    }
}

/// P0 empty PC card with inline scanning loader, primer, or Settings recovery + 3-way CTAs.
struct EmptyPcCardView: View, Equatable {
    let state: EmptyPcCardState
    let primary: @MainActor () -> Void
    let custom: @MainActor () -> Void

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
            if let scanningText = state.scanningText {
                HStack(spacing: DishSpace.s3) {
                    ProgressView()
                        .controlSize(.small)
                    Text(scanningText)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
            VStack(spacing: DishSpace.s4) {
                Button(state.primaryTitle, action: primary)
                    .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                Button(state.customTitle, action: custom)
                    .buttonStyle(DishCardActionStyle(emphasis: .tonal))
            }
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
