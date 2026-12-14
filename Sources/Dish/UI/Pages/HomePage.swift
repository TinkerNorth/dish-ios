// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// What the Home tab's cards and toolbar do.
struct HomeActions {
    let open: @MainActor (Page) -> Void
    let actController: @MainActor (ControllerAction) -> Void
    let actPC: @MainActor (ConnectionRowAction) -> Void
    let addController: @MainActor () -> Void
    let addPC: @MainActor () -> Void
    let openSettings: @MainActor (URL) -> Void
    let openAdapter: @MainActor () -> Void
    let refresh: @MainActor () async -> Void

    @MainActor static let preview = HomeActions(
        open: { _ in },
        actController: { _ in },
        actPC: { _ in },
        addController: {},
        addPC: {},
        openSettings: { _ in },
        openAdapter: {},
        refresh: {}
    )
}

/// The Home tab (D-62, D-63): fluid Controller and PC cards in a single column
/// on iPhone and a 2-column fluid grid (`iPadHomeColumn = 360 pt`) on regular iPad.
struct HomePage: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.settingsURL) private var settingsURL
    @Environment(\.openURL) private var openURL
    @Environment(\.windowFacts) private var window

    var body: some View {
        HomePageBody(
            state: homePageState(
                controllers: model.controllersFacts,
                connections: model.connectionsFacts,
                settingsURL: settingsURL,
                window: window
            ),
            actions: HomeActions(
                open: open,
                actController: actController,
                actPC: actPC,
                addController: addController,
                addPC: addPC,
                openSettings: { openURL($0) },
                openAdapter: openAdapter,
                refresh: refresh
            )
        )
        .onAppear { model.pageAppeared(.connections) }
        .onDisappear { model.pageDisappeared(.connections) }
    }

    private func open(_ page: Page) {
        navigation.send(.push(page))
    }

    private func actController(_ action: ControllerAction) {
        ControllerActionRouter(model: model, navigation: navigation).perform(action)
    }

    private func actPC(_ action: ConnectionRowAction) {
        switch action {
        case let .pair(serverId): navigation.send(.openSheet(.pair(serverId: serverId)))
        case let .connect(id): model.connect(id)
        case let .reconnect(id): model.reconnect(id)
        case let .cancel(id): model.disconnect(id)
        case let .disconnect(id): model.disconnect(id)
        case let .forget(id): model.forget(id)
        case let .openMouse(id):
            model.openMouse(for: id)
            navigation.send(.openPlay(.mouse))
        case .updateDish:
            if let url = DishLinks.website {
                openURL(url)
            }
        }
    }

    private func addController() {
        navigation.send(.openSetup(.addController))
    }

    private func addPC() {
        navigation.send(.openSheet(.addByAddress))
    }

    private func openAdapter() {
        navigation.send(.openSheet(.lightningAdapter))
    }

    private func refresh() async {
        await model.refreshConnections()
    }
}

struct HomePageBody: View {
    let state: HomePageState
    let actions: HomeActions

    @State private var measuredWidth: CGFloat = 0

    var body: some View {
        let twoColumns = homeResolvedTwoColumns(measuredWidth: measuredWidth, fallback: state.twoColumns, pageInset: state.pageInset)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.cardGap) {
                if let banner = state.networkBanner {
                    ErrorBanner(tone: banner.tone, title: banner.title, detail: banner.detail)
                }
                if let denied = state.denied {
                    BlockerCard(
                        symbol: DishSymbol.wifi,
                        title: denied.title,
                        bodyText: denied.body,
                        actionTitle: denied.openSettings,
                        caption: denied.caption,
                        action: settingsAction(for: denied.settingsURL)
                    )
                }
                if twoColumns {
                    twoColumnGrid
                } else {
                    SectionEyebrow(title: state.controllersTitle, color: DishTheme.muted)
                    controllerSectionItems
                    SectionEyebrow(title: state.pcsTitle, color: DishTheme.muted)
                        .padding(.top, DishSpace.s8)
                    pcSectionItems
                }
            }
            .padding(state.pageInset)
            .frame(maxWidth: DishSize.contentMaxGrid)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { measuredWidth = $0 }
        .refreshable { await actions.refresh() }
        .background(DishTheme.background)
        .navigationTitle(state.title)
        .navigationBarTitleDisplayMode(state.titleDisplayMode)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(state.addControllerTitle, systemImage: "gamecontroller", action: actions.addController)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(state.addPCTitle, systemImage: DishSymbol.add, action: actions.addPC)
            }
        }
    }

    private func settingsAction(for url: URL?) -> (@MainActor () -> Void)? {
        guard let url else { return nil }
        return { actions.openSettings(url) }
    }

    private var twoColumnGrid: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: DishSpace.cardGap, alignment: .top),
                GridItem(.flexible(), spacing: DishSpace.cardGap, alignment: .top)
            ],
            alignment: .leading,
            spacing: DishSpace.s12
        ) {
            controllersColumn
            pcsColumn
        }
    }

    private var controllersColumn: some View {
        LazyVStack(alignment: .leading, spacing: DishSpace.cardGap) {
            SectionEyebrow(title: state.controllersTitle, color: DishTheme.muted)
            controllerSectionItems
        }
    }

    private var pcsColumn: some View {
        LazyVStack(alignment: .leading, spacing: DishSpace.cardGap) {
            SectionEyebrow(title: state.pcsTitle, color: DishTheme.muted)
            pcSectionItems
        }
    }

    @ViewBuilder private var controllerSectionItems: some View {
        if let empty = state.emptyControllers {
            EmptyControllerCardView(state: empty, add: actions.addController)
        } else {
            ForEach(state.controllerCards) { card in
                ControllerCardView(state: card, open: actions.open, act: actions.actController)
            }
        }
        if let adapter = state.adapter {
            AdapterNoteRow(state: adapter, more: actions.openAdapter)
                .padding(DishSpace.cardInset)
                .background(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous).fill(DishTheme.surface))
                .overlay(
                    RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                        .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
                )
        }
    }

    @ViewBuilder private var pcSectionItems: some View {
        if let empty = state.emptyPCs {
            EmptyPcCardView(state: empty, add: actions.addPC)
        } else {
            ForEach(state.pcCards) { card in
                PcCardView(state: card, open: actions.open, act: actions.actPC)
            }
        }
    }
}
