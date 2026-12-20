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
    let manageConnections: @MainActor () -> Void
    let customConnection: @MainActor () -> Void
    let primeLocalNetwork: @MainActor () -> Void
    let openSettings: @MainActor (URL) -> Void
    let openAdapter: @MainActor () -> Void
    let refresh: @MainActor () async -> Void

    @MainActor static let preview = HomeActions(
        open: { _ in },
        actController: { _ in },
        actPC: { _ in },
        addController: {},
        manageConnections: {},
        customConnection: {},
        primeLocalNetwork: {},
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
            scrollToTopToken: navigation.scrollToTopToken(for: .home),
            actions: HomeActions(
                open: open,
                actController: actController,
                actPC: actPC,
                addController: addController,
                manageConnections: manageConnections,
                customConnection: customConnection,
                primeLocalNetwork: model.primeLocalNetwork,
                openSettings: { openURL($0) },
                openAdapter: openAdapter,
                refresh: refresh
            )
        )
        .onAppear { model.pageAppeared(.home) }
        .onDisappear { model.pageDisappeared(.home) }
    }

    private func open(_ page: Page) {
        navigation.send(.push(page))
    }

    private func actController(_ action: ControllerAction) {
        ControllerActionRouter(model: model, navigation: navigation).perform(action)
    }

    private func actPC(_ action: ConnectionRowAction) {
        switch action {
        case let .open(id): open(.pcDetail(id: id))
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

    private func manageConnections() {
        navigation.send(.select(.connections))
    }

    private func customConnection() {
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
    var scrollToTopToken = 0
    let actions: HomeActions

    @State private var measuredWidth: CGFloat = 0

    var body: some View {
        let twoColumns = homeResolvedTwoColumns(measuredWidth: measuredWidth, fallback: state.twoColumns, pageInset: state.pageInset)
        ScrollViewReader { proxy in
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
                        connectionsHeader
                            .padding(.top, DishSpace.s8)
                        pcSectionItems
                    }
                }
                .padding(state.pageInset)
                .frame(maxWidth: DishSize.contentMaxGrid)
                .frame(maxWidth: .infinity)
                .background(alignment: .top) { ScrollTopAnchorView() }
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { measuredWidth = $0 }
            .modifier(RefreshableWhenPrimed(enabled: state.canRefresh, action: actions.refresh))
            .onChange(of: scrollToTopToken) { _, _ in
                withAnimation { proxy.scrollTo(ScrollTopAnchor.top, anchor: .top) }
            }
        }
        .background(DishTheme.background)
        .navigationTitle(state.title)
        .navigationBarTitleDisplayMode(state.titleDisplayMode)
        .toolbar {
            if let addControllerTitle = state.addControllerTitle {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(addControllerTitle, systemImage: "gamecontroller", action: actions.addController)
                }
            }
            if let menu = state.connectionsMenu {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(menu.manageTitle, systemImage: DishSymbol.pc, action: actions.manageConnections)
                        Button(menu.customTitle, systemImage: DishSymbol.add, action: actions.customConnection)
                    } label: {
                        Image(systemName: DishSymbol.add)
                    }
                    .accessibilityLabel(state.pcsTitle)
                }
            }
        }
    }

    private var connectionsHeader: some View {
        HStack {
            SectionEyebrow(title: state.pcsTitle, color: DishTheme.muted)
            Spacer()
            if let manageTitle = state.manageConnectionsTitle {
                Button(manageTitle, action: actions.manageConnections)
                    .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
            }
        }
    }

    private func settingsAction(for url: URL?) -> (@MainActor () -> Void)? {
        guard let url else { return nil }
        return { actions.openSettings(url) }
    }

    private var twoColumnGrid: some View {
        HStack(alignment: .top, spacing: DishSpace.cardGap) {
            controllersColumn
                .frame(maxWidth: .infinity, alignment: .leading)
            pcsColumn
                .frame(maxWidth: .infinity, alignment: .leading)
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
            connectionsHeader
            pcSectionItems
        }
    }

    @ViewBuilder private var controllerSectionItems: some View {
        if let empty = state.emptyControllers {
            EmptyControllerCardView(state: empty, add: actions.addController)
                .equatable()
        } else {
            ForEach(state.controllerCards) { card in
                ControllerCardView(state: card, open: actions.open, act: actions.actController)
                    .equatable()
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
            EmptyPcCardView(state: empty, primary: { performEmptyPrimary(empty) }, custom: actions.customConnection)
                .equatable()
        } else {
            ForEach(state.pcCards) { card in
                PcCardView(state: card, open: actions.open, act: actions.actPC) { liveCard in
                    PcLiveOnlineStatusLabel(connectionId: liveCard.id, font: DishFont.body, color: liveCard.statusColor)
                }
                .equatable()
            }
        }
    }

    private func performEmptyPrimary(_ empty: EmptyPcCardState) {
        switch empty.primaryAction {
        case .addConnection:
            actions.manageConnections()
        case .continuePrimer:
            actions.primeLocalNetwork()
        case .openSettings:
            if let url = empty.settingsURL {
                actions.openSettings(url)
            }
        }
    }
}
