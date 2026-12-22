// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// What the Bindings Home tab's cards, readiness pills, and toolbar do.
struct HomeActions {
    let open: @MainActor (Page) -> Void
    let selectTab: @MainActor (Tab) -> Void
    let actBinding: @MainActor (BindingAction) -> Void
    let addBinding: @MainActor () -> Void
    let openSettings: @MainActor (URL) -> Void
    let refresh: @MainActor () async -> Void

    @MainActor static let preview = HomeActions(
        open: { _ in },
        selectTab: { _ in },
        actBinding: { _ in },
        addBinding: {},
        openSettings: { _ in },
        refresh: {}
    )
}

/// D-88 Place 1 Home tab: Pure Bindings ONLY, with calm `N-1` readiness pills
/// and a Content-Space Grid (`LazyVStack` / 2-column `LazyVGrid` on iPad).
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
                hasLiveSession: model.hasActiveStreamingSession,
                settingsURL: settingsURL,
                window: window
            ),
            scrollToTopToken: navigation.scrollToTopToken(for: .home),
            actions: HomeActions(
                open: open,
                selectTab: selectTab,
                actBinding: actBinding,
                addBinding: addBinding,
                openSettings: { openURL($0) },
                refresh: refresh
            )
        )
        .onAppear { model.pageAppeared(.home) }
        .onDisappear { model.pageDisappeared(.home) }
    }

    private func open(_ page: Page) {
        navigation.send(.push(page))
    }

    private func selectTab(_ tab: Tab) {
        navigation.send(.select(tab))
    }

    private func actBinding(_ action: BindingAction) {
        switch action {
        case let .openBinding(slotId):
            navigation.send(.push(.editBinding(controllerId: slotId, preselectedPcId: nil)))
        case .openGamepad:
            navigation.send(.openPlay(.gamepad))
        case let .openTouchpad(slotId):
            model.aimPlay(at: slotId)
            navigation.send(.openPlay(.touchpad))
        case let .pair(serverId):
            navigation.send(.openSheet(.pair(serverId: serverId)))
        case let .reconnect(connectionId):
            model.reconnect(connectionId)
        case let .tryAgain(slotId, connectionId):
            model.bind(slotId: slotId, to: connectionId)
        case let .unbind(slotId):
            model.unbind(slotId: slotId)
        case let .unbindIdle(slotId, control):
            unbindIdle(slotId, control)
        }
    }

    private func unbindIdle(_ slotId: String, _ control: UnbindControlState) {
        model.unbind(slotId: slotId)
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
                    if !state.readinessPills.isEmpty {
                        readinessStrip(twoColumns: twoColumns)
                    }
                    bindingsHeader
                    bindingsContent(twoColumns: twoColumns)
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
            if let addTitle = state.addBindingTitle {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(addTitle, systemImage: DishSymbol.add, action: actions.addBinding)
                }
            }
        }
    }

    @ViewBuilder
    private func readinessStrip(twoColumns: Bool) -> some View {
        if twoColumns {
            HStack(spacing: DishSpace.cardGap) {
                ForEach(state.readinessPills) { pill in
                    ReadinessPillView(state: pill, select: actions.selectTab)
                        .equatable()
                }
            }
        } else {
            LazyVStack(alignment: .leading, spacing: DishSpace.s4) {
                ForEach(state.readinessPills) { pill in
                    ReadinessPillView(state: pill, select: actions.selectTab)
                        .equatable()
                }
            }
        }
    }

    private var bindingsHeader: some View {
        HStack {
            SectionEyebrow(title: state.bindingsTitle, color: DishTheme.muted)
            Spacer()
            if let addTitle = state.addBindingTitle {
                Button(action: actions.addBinding) {
                    Label(addTitle, systemImage: DishSymbol.add)
                }
                .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
            }
        }
    }

    @ViewBuilder
    private func bindingsContent(twoColumns: Bool) -> some View {
        if let empty = state.emptyBindings {
            EmptyBindingCardView(state: empty, add: actions.addBinding)
                .equatable()
        } else if twoColumns {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(minimum: DishSize.cardMinWidth), spacing: DishSpace.cardGap, alignment: .top),
                    GridItem(.flexible(minimum: DishSize.cardMinWidth), spacing: DishSpace.cardGap, alignment: .top)
                ],
                alignment: .leading,
                spacing: DishSpace.cardGap
            ) {
                bindingCardItems
            }
        } else {
            LazyVStack(alignment: .leading, spacing: DishSpace.cardGap) {
                bindingCardItems
            }
        }
    }

    private var bindingCardItems: some View {
        ForEach(state.bindingCards) { card in
            BindingCardView(state: card, open: actions.open, act: actions.actBinding) { liveCard in
                BindingLiveRatesLabel(slotId: liveCard.id, connectionId: liveCard.destinationId, fallback: liveCard.ratesValue)
            }
            .equatable()
        }
    }

    private func settingsAction(for url: URL?) -> (@MainActor () -> Void)? {
        guard let url else { return nil }
        return { actions.openSettings(url) }
    }
}
