// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// What the Connections cards and toolbar do: a paired card opens its PC's
/// page, Pair opens the sheet, Connect/Disconnect/Open mouse act on the session,
/// Forget drops the PC, the toolbar's plus adds a PC by address, and a pull
/// looks again.
struct ConnectionsActions {
    let open: @MainActor (Page) -> Void
    let act: @MainActor (ConnectionRowAction) -> Void
    let add: @MainActor () -> Void
    let refresh: @MainActor () async -> Void
    /// A scan without the wait, for the split layout's Scan.
    let rescan: @MainActor () -> Void

    @MainActor static let preview = ConnectionsActions(open: { _ in }, act: { _ in }, add: {}, refresh: {}, rescan: {})
}

/// The Connections tab (D-62, D-63): fluid `PcCardView` cards for paired PCs
/// (Satellite + Moonlight unified) and PCs found on Wi-Fi, with NWPathMonitor
/// offline/cellular banner and Local Network denied blocker.
struct ConnectionsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.settingsURL) private var settingsURL
    @Environment(\.openURL) private var openURL
    @Environment(\.windowFacts) private var window

    var body: some View {
        let layout = tabLayout(.connections, window: window)
        ConnectionsPageBody(
            state: connectionsPageState(facts: model.connectionsFacts, settingsURL: settingsURL),
            layout: layout,
            pageInset: tabPageInset(layout: layout, window: window),
            titleDisplayMode: rootTitleDisplayMode(compactHeight: window.isCompactHeight),
            selection: listSelection(navigation.listSelection(of: .connections), layout: layout),
            actions: ConnectionsActions(open: open, act: act, add: addByAddress, refresh: refresh, rescan: model.startScan)
        )
        .onAppear { model.pageAppeared(.connections) }
        .onDisappear { model.pageDisappeared(.connections) }
    }

    private func open(_ page: Page) {
        navigation.send(.show(page, in: .connections))
    }

    private func act(_ action: ConnectionRowAction) {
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

    private func addByAddress() {
        navigation.send(.openSheet(.addByAddress))
    }

    private func refresh() async {
        await model.refreshConnections()
    }
}

struct ConnectionsPageBody: View {
    let state: ConnectionsPageState
    var layout = TabLayout.stack
    var pageInset: CGFloat = DishSpace.page
    var titleDisplayMode: NavigationBarItem.TitleDisplayMode = .large
    var selection: Binding<Page?>?
    let actions: ConnectionsActions

    var body: some View {
        content
            .refreshable { await actions.refresh() }
            .background(DishTheme.background)
            .navigationTitle(state.title)
            .navigationBarTitleDisplayMode(titleDisplayMode)
            .toolbar {
                if layout == .split {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(state.scan, systemImage: DishSymbol.rescan, action: actions.rescan)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(state.add, systemImage: DishSymbol.add, action: actions.add)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch state.content {
        case let .denied(denied):
            PullableEmptyState { NetworkDeniedView(state: denied) }
        case let .empty(title, body):
            PullableEmptyState {
                VStack(spacing: DishSpace.s8) {
                    if let banner = state.networkBanner {
                        ErrorBanner(tone: banner.tone, title: banner.title, detail: banner.detail)
                            .padding(.horizontal, pageInset)
                    }
                    ContentUnavailableView(title, systemImage: satelliteSymbol, description: Text(body))
                }
            }
        case let .list(list):
            ConnectionsCardList(
                state: list,
                networkBanner: state.networkBanner,
                pageInset: pageInset,
                shown: selection?.wrappedValue,
                actions: actions
            )
        }
    }
}

private struct PullableEmptyState<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content.containerRelativeFrame([.horizontal, .vertical])
        }
    }
}

/// Fluid card list for PAIRED, FOUND ON, Moonlight hosts, and footnote.
private struct ConnectionsCardList: View {
    let state: ConnectionsListState
    let networkBanner: NetworkBannerState?
    let pageInset: CGFloat
    let shown: Page?
    let actions: ConnectionsActions

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.s8) {
                if let banner = networkBanner {
                    ErrorBanner(tone: banner.tone, title: banner.title, detail: banner.detail)
                }
                if let paired = state.paired {
                    LazyVStack(alignment: .leading, spacing: DishSpace.cardGap) {
                        SectionEyebrow(title: paired.title, color: DishTheme.muted)
                        ForEach(paired.cards) { card in
                            PcCardView(
                                state: card,
                                selected: isCardSelected(card.page, shown: shown),
                                open: actions.open,
                                act: actions.act
                            )
                        }
                    }
                }
                if let found = state.found {
                    LazyVStack(alignment: .leading, spacing: DishSpace.cardGap) {
                        FoundHeader(state: found)
                        ForEach(found.cards) { card in
                            PcCardView(state: card, open: actions.open, act: actions.act)
                        }
                    }
                }
                moonlightCard
                Text(state.footnote)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
            .padding(pageInset)
            .frame(maxWidth: DishSize.contentMaxReading)
            .frame(maxWidth: .infinity)
        }
    }

    private var moonlightCard: some View {
        Button { actions.open(.moonlightHosts) } label: {
            HStack(spacing: DishSpace.s6) {
                RowGlyph(symbol: "desktopcomputer")
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(state.moonlightTitle).font(DishFont.headline).foregroundStyle(DishTheme.onSurface)
                    Text(state.moonlightHint).font(DishFont.detail).foregroundStyle(DishTheme.muted)
                }
                Spacer()
                Image(systemName: DishSymbol.disclosure).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
            .padding(DishSpace.cardInset)
            .background(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous).fill(DishTheme.surface))
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
            )
        }
        .buttonStyle(.card)
    }
}

/// FOUND ON <network>, with the spinner while discovery looks.
struct FoundHeader: View {
    let state: FoundSectionState

    var body: some View {
        HStack(spacing: DishSpace.s3) {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
            Spacer()
            if let searching = state.searching {
                ProgressView()
                Text(searching).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
        }
    }
}

/// D3: Local Network is off. Open Settings goes to Dish's page in the
/// Settings app, and the caption says where the switch is.
struct NetworkDeniedView: View {
    let state: NetworkDeniedState

    @Environment(\.openURL) private var openURL

    var body: some View {
        ContentUnavailableView {
            Label(state.title, systemImage: "wifi.slash")
        } description: {
            Text(state.body)
        } actions: {
            if let url = state.settingsURL {
                Button(state.openSettings) { openURL(url) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
            }
            Text(state.caption).font(DishFont.monoDetail).foregroundStyle(DishTheme.muted)
        }
    }
}

#Preview("Connections") {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let facts = ShellFacts(
        controllers: [],
        attachedPads: [],
        paired: [
            ConnectionFact(
                id: "1",
                name: "Living Room PC",
                address: "192.168.1.20",
                kind: .satellite,
                state: .online(latencyMs: 4, controllers: 3)
            ),
            ConnectionFact(
                id: "2",
                name: "Office PC",
                address: "192.168.1.30",
                kind: .satellite,
                state: .offline(lastSeen: now.addingTimeInterval(-86400))
            )
        ],
        found: [ConnectionFact(id: "3", name: "Den PC", address: "192.168.1.40", kind: .satellite, state: .needsPairing)],
        scanning: true,
        session: nil,
        localNetwork: .allowed,
        preferences: PreferencesFacts(deviceName: "", keepScreenOn: true, dimAfter: .twentySeconds, appearance: .system),
        now: now,
        setup: nil
    )
    NavigationStack {
        ConnectionsPageBody(state: connectionsPageState(facts: facts.connectionsFacts, settingsURL: nil), actions: .preview)
    }
}
