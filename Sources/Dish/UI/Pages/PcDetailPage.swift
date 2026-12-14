// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// What a PC page's buttons do: Re-pair opens the sheet, Connect/Disconnect
/// move the session, Open mouse starts Protocol v5 pointer control, Forget
/// drops the PC and pops the page.
struct PcActions {
    let act: @MainActor (PcAction) -> Void
    let open: @MainActor (Page) -> Void
    let forget: @MainActor () -> Void

    @MainActor static let preview = PcActions(act: { _ in }, open: { _ in }, forget: {})
}

/// Connections › a paired PC (D2, D-69, D-70, D-75): unified Satellite + Moonlight
/// detail with SlotMeterView, privacy-isolated elsewhere count, Protocol v5
/// Open mouse, TOFU security state, receiver capabilities, and Forget dialog.
struct PcDetailPage: View {
    let id: String

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        PcDetailPageBody(
            state: pcDetailPageState(connections: model.connectionsFacts, controllers: model.controllersFacts.controllers, id: id),
            actions: PcActions(act: act, open: openPage, forget: forget)
        )
    }

    private func openPage(_ page: Page) {
        navigation.send(.push(page))
    }

    private func act(_ action: PcAction) {
        switch action {
        case .repair: navigation.send(.openSheet(.pair(serverId: id)))
        case .connect: model.connect(id)
        case .reconnect: model.reconnect(id)
        case .cancel: model.disconnect(id)
        case .disconnect: model.disconnect(id)
        case .openMouse:
            model.openMouse(for: id)
            navigation.send(.openPlay(.mouse))
        }
    }

    /// The page pops before the PC goes, so it never reads gone.
    private func forget() {
        navigation.send(.pop)
        model.forget(id)
    }
}

struct PcDetailPageBody: View {
    let state: PcDetailPageState
    let actions: PcActions

    var body: some View {
        List {
            switch state.content {
            case let .pc(pc):
                PcSections(state: pc, actions: actions)
            case let .gone(message):
                ContentUnavailableView(state.title, systemImage: satelliteSymbol, description: Text(message))
                    .listRowBackground(EmptyView())
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .readingColumn()
        .navigationTitle(state.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PcSections: View {
    let state: PcDetailState
    let actions: PcActions

    @State private var forgetAsked = false

    var body: some View {
        Section {
            PcStatusCard(state: state.status)
        }
        .listRowBackground(DishTheme.surface)
        if let mouse = state.mouseAction {
            Section {
                PcMouseActionRow(state: mouse) { actions.act(.openMouse) }
            }
            .listRowBackground(DishTheme.surface)
        }
        Section {
            if let meter = state.carrying.slotMeter {
                SlotMeterView(state: meter)
                    .padding(.vertical, DishSpace.s2)
            }
            if let empty = state.carrying.empty {
                Text(empty).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
            ForEach(state.carrying.rows) { row in
                carriedRow(row)
            }
            if let elsewhere = state.carrying.elsewhereNote {
                Text(elsewhere).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
        } header: {
            SectionEyebrow(title: state.carrying.title, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
        if let carries = state.carries {
            Section {
                CarryColumnsView(sends: carries.sends, getsBack: carries.getsBack)
            } header: {
                SectionEyebrow(title: carries.title, color: DishTheme.muted)
            }
            .listRowBackground(DishTheme.surface)
        }
        if let security = state.security {
            Section {
                ErrorBanner(tone: security.tone, title: security.headline, detail: security.detail)
                    .listRowInsets(EdgeInsets())
            } header: {
                SectionEyebrow(title: security.title, color: DishTheme.muted)
            }
            .listRowBackground(EmptyView())
        }
        Section {
            ForEach(state.actions) { action in
                RowButton { actions.act(action.action) } label: {
                    Text(action.title).font(DishFont.body).foregroundStyle(DishTheme.primary)
                }
            }
            RowButton(action: askForget) {
                Text(state.forget.button).font(DishFont.body).foregroundStyle(DishTheme.error)
            }
            .modifier(ForgetDialog(state: state.forget, isPresented: $forgetAsked, forget: actions.forget))
        }
        .listRowBackground(DishTheme.surface)
    }

    private func carriedRow(_ row: CarriedControllerState) -> some View {
        RowButton { actions.open(.controller(id: row.id)) } label: {
            HStack(spacing: DishSpace.s3) {
                Text(row.name).font(DishFont.body).foregroundStyle(DishTheme.onSurface)
                Spacer()
                Text(row.slot).font(DishFont.monoDetail).foregroundStyle(DishTheme.muted)
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
    }

    private func askForget() {
        forgetAsked = true
    }
}

private struct PcMouseActionRow: View {
    let state: PcMouseActionState
    let open: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Button(action: open) {
                Label(state.title, systemImage: DishSymbol.mouse)
            }
            .buttonStyle(DishCardActionStyle(emphasis: .tonal))
            .disabled(state.disabled)
            .accessibilityHint(Text(state.accessibilityHint))
            if let detail = state.detail {
                Text(detail)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
        .padding(.vertical, DishSpace.s2)
    }
}

private struct PcStatusCard: View {
    let state: PcStatusState

    var body: some View {
        HStack(spacing: DishSpace.s6) {
            RowGlyph(symbol: state.symbol)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                HStack(spacing: DishSpace.s3) {
                    StatusMarkView(mark: state.mark)
                    Text(state.line).font(DishFont.headline).foregroundStyle(state.lineColor)
                }
                Text(state.detail).font(DishFont.monoDetail).foregroundStyle(DishTheme.muted)
            }
        }
        .padding(.vertical, DishSpace.s4)
        .accessibilityElement(children: .combine)
    }
}
