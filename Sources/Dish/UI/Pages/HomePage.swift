// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Commands for the Home inventories (Play cards + bindings, controllers, connections).
struct HomeActions {
    let open: @MainActor (Page) -> Void
    let actPlay: @MainActor (PlayCardAction) -> Void
    let actController: @MainActor (ControllerAction) -> Void
    let actPC: @MainActor (ConnectionRowAction) -> Void
    let actBinding: @MainActor (BindingAction) -> Void
    let addBinding: @MainActor () -> Void
    let openSettings: @MainActor (URL) -> Void
    let refresh: @MainActor () async -> Void
    var fetchArt: DishArtworkFetcher = noOpArtworkFetcher
}

struct HomePage: View {
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(PlaySessionStore.self) private var playStore
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(DiagnosticsStore.self) private var diagnosticsStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.settingsURL) private var settingsURL
    @Environment(\.openURL) private var openURL
    @Environment(\.windowFacts) private var window

    var body: some View {
        HomePageBody(
            state: homePageState(
                controllers: controllersStore.controllersFacts,
                connections: connectionsStore.connectionsFacts,
                homeCards: playStore.homePlayCardsFacts,
                forwarding: controllersStore.forwardingFacts,
                settingsURL: settingsURL,
                window: window
            ),
            scrollToTopToken: navigation.scrollToTopToken(for: .home),
            actions: HomeActions(
                open: open,
                actPlay: actPlay,
                actController: actController,
                actPC: actPC,
                actBinding: actBinding,
                addBinding: addBinding,
                openSettings: { openURL($0) },
                refresh: refresh,
                fetchArt: makeArtworkFetcher()
            )
        )
        .onAppear { diagnosticsStore.pageAppeared(.home) }
        .onDisappear { leaveHome() }
    }

    private func leaveHome() {
        diagnosticsStore.pageDisappeared(.home)
        playStore.clearPendingPlayTiles()
    }

    private func open(_ page: Page) {
        navigation.send(.push(page))
    }

    private func actPlay(_ action: PlayCardAction) {
        switch action {
        case let .openPcDetail(id):
            navigation.send(.push(.pcDetail(id: id)))
        case let .openGameLibrary(pcId):
            navigation.send(.push(.gameLibrary(pcId: pcId)))
        case let .openGameDetail(pcId, appId):
            navigation.send(.openSheet(.gameDetail(pcId: pcId, appId: appId)))
        case let .closeApp(pcId, appId):
            playStore.performScreen(.closeApp(appId), on: pcId)
        case let .pressTile(pcId, appId, cardStaysInView):
            if case let .openJoinChoice(joinPcId, joinAppId) = playStore.requestPlay(
                appId: appId,
                on: pcId,
                cardStaysInView: cardStaysInView
            ) {
                navigation.send(.openSheet(.multiStreamJoin(pcId: joinPcId, appId: joinAppId)))
            }
        case let .showHere(pcId):
            if case let .openJoinChoice(joinPcId, joinAppId) = playStore.requestPlay(appId: nil, on: pcId) {
                navigation.send(.openSheet(.multiStreamJoin(pcId: joinPcId, appId: joinAppId)))
            }
        case let .joinStream(pcId):
            navigation.send(.openSheet(.multiStreamJoin(pcId: pcId, appId: nil)))
        case let .soundHere(pcId, enabled):
            playStore.performScreen(.setSoundHere(enabled), on: pcId)
        case let .soundWithScreen(pcId):
            playStore.performScreen(.setSoundWithPicture, on: pcId)
        case let .stop(pcId):
            playStore.performScreen(.stopStreaming, on: pcId)
        case let .reconnect(pcId):
            connectionsStore.reconnect(pcId)
        case let .pairAgain(pcId):
            navigation.send(.openSheet(.pair(serverId: pcId)))
        case let .openDestination(pcId):
            navigation.send(.openSheet(.playDestination(pcId: pcId)))
        case let .openCastRemote(pcId):
            navigation.send(.openSheet(.castRemote(pcId: pcId)))
        case .updateDish:
            if let url = DishLinks.website {
                openURL(url)
            }
        }
    }

    private func actController(_ action: ControllerAction) {
        ControllerActionRouter(
            controllersStore: controllersStore,
            connectionsStore: connectionsStore,
            playStore: playStore,
            navigation: navigation
        ).perform(action)
    }

    private func actPC(_ action: ConnectionRowAction) {
        ConnectionActionRouter(
            connectionsStore: connectionsStore,
            playStore: playStore,
            navigation: navigation,
            open: open,
            openURL: openURL
        ).perform(action)
    }

    private func actBinding(_ action: BindingAction) {
        switch action {
        case let .openBinding(slotId):
            navigation.send(.push(.editBinding(controllerId: slotId, preselectedPcId: nil)))
        case .openGamepad:
            navigation.send(.openPlay(.gamepad))
        case let .openTouchpad(slotId):
            playStore.aimPlay(at: slotId)
            navigation.send(.openPlay(.touchpad))
        case let .pair(serverId):
            navigation.send(.openSheet(.pair(serverId: serverId)))
        case let .reconnect(connectionId):
            connectionsStore.reconnect(connectionId)
        case let .tryAgain(slotId, connectionId):
            controllersStore.bind(slotId: slotId, to: connectionId)
        case let .unbind(slotId):
            controllersStore.unbind(slotId: slotId)
        case let .unbindIdle(slotId, control):
            unbindIdle(slotId, control)
        }
    }

    private func unbindIdle(_ slotId: String, _ control: UnbindControlState) {
        controllersStore.unbind(slotId: slotId)
        navigation.showToast(ToastMessage(
            message: control.toastMessage,
            actionTitle: control.undoTitle,
            undoSlotId: slotId,
            undoConnectionId: control.previousConnectionId
        ))
    }

    private func addBinding() {
        navigation.send(.openSetup(.addController))
    }

    private func refresh() async {
        await connectionsStore.refreshConnections()
    }

    private func makeArtworkFetcher() -> DishArtworkFetcher {
        let store = libraryStore
        return { request, etag in
            await store.fetchAppArtworkBytes(
                pcId: request.pcId,
                appId: request.appId,
                kind: request.kind,
                ifNoneMatch: etag
            )
        }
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
                    inventories(twoColumns: twoColumns)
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
        .toolbarTitleDisplayMode(state.titleDisplayMode.displayMode)
        .toolbar {
            if let addTitle = state.addBindingTitle {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: actions.addBinding) {
                        ViewThatFits(in: .horizontal) {
                            Label(addTitle, systemImage: DishSymbol.add).labelStyle(.titleAndIcon).fixedSize()
                            Image(systemName: DishSymbol.add)
                        }
                    }
                    .accessibilityLabel(addTitle)
                    .accessibilityIdentifier("home.addBinding")
                }
            }
        }
    }

    @ViewBuilder
    private func inventories(twoColumns: Bool) -> some View {
        playSection(twoColumns: twoColumns)
        if let empty = state.emptyBindings {
            EmptyBindingCardView(state: empty, add: actions.addBinding)
                .equatable()
        }
        bindingsSection(twoColumns: twoColumns)
        controllersSection(twoColumns: twoColumns)
        connectionsSection(twoColumns: twoColumns)
    }

    @ViewBuilder
    private func playSection(twoColumns: Bool) -> some View {
        if !state.playCards.isEmpty {
            SectionEyebrow(title: state.playTitle, color: DishTheme.muted)
                .accessibilityIdentifier("home.playSection")
            grid(twoColumns: twoColumns) {
                ForEach(state.playCards) { card in
                    PlayCardView(state: card, fetchArt: actions.fetchArt, act: actions.actPlay)
                        .equatable()
                }
            }
        }
    }

    @ViewBuilder
    private func bindingsSection(twoColumns: Bool) -> some View {
        if !state.bindingCards.isEmpty {
            SectionEyebrow(title: state.bindingsTitle, color: DishTheme.muted)
            grid(twoColumns: twoColumns) {
                ForEach(state.bindingCards) { card in
                    BindingCardView(state: card, open: actions.open, act: actions.actBinding) { live in
                        BindingLiveRatesLabel(slotId: live.id, connectionId: live.destinationId, kind: live.rateKind)
                    }
                    .equatable()
                }
            }
        }
    }

    @ViewBuilder
    private func controllersSection(twoColumns: Bool) -> some View {
        if !state.controllerCards.isEmpty {
            SectionEyebrow(title: state.controllersTitle, color: DishTheme.muted)
                .accessibilityIdentifier("home.availableControllers")
            grid(twoColumns: twoColumns) {
                ForEach(state.controllerCards) { card in
                    ControllerCardView(state: card, open: actions.open, act: actions.actController)
                        .equatable()
                }
            }
        }
    }

    @ViewBuilder
    private func connectionsSection(twoColumns: Bool) -> some View {
        if !state.connectionCards.isEmpty {
            SectionEyebrow(title: state.connectionsTitle, color: DishTheme.muted)
            grid(twoColumns: twoColumns) {
                ForEach(state.connectionCards) { card in
                    PcCardView(state: card, identifierPrefix: "home.pc", open: actions.open, act: actions.actPC) { live in
                        PcLiveOnlineStatusLabel(connectionId: live.id, font: DishFont.body, color: live.statusColor)
                    }
                    .equatable()
                }
            }
        }
    }

    @ViewBuilder
    private func grid(twoColumns: Bool, @ViewBuilder content: () -> some View) -> some View {
        if twoColumns {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(minimum: DishSize.cardMinWidth), spacing: DishSpace.cardGap, alignment: .top),
                    GridItem(.flexible(minimum: DishSize.cardMinWidth), spacing: DishSpace.cardGap, alignment: .top)
                ],
                alignment: .leading,
                spacing: DishSpace.cardGap,
                content: content
            )
        } else {
            LazyVStack(alignment: .leading, spacing: DishSpace.cardGap, content: content)
        }
    }

    private func settingsAction(for url: URL?) -> (@MainActor () -> Void)? {
        guard let url else { return nil }
        return { actions.openSettings(url) }
    }
}
