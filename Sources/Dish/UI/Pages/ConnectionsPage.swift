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
    let primeLocalNetwork: @MainActor () -> Void
    let refresh: @MainActor () async -> Void
    /// Scan again, available on both compact stack and split toolbars as well as the empty card.
    let rescan: @MainActor () -> Void
    let openExternal: @MainActor (URL?) -> Void

    @MainActor static let preview = ConnectionsActions(
        open: { _ in },
        act: { _ in },
        add: {},
        primeLocalNetwork: {},
        refresh: {},
        rescan: {},
        openExternal: { _ in }
    )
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
            scrollToTopToken: navigation.scrollToTopToken(for: .connections),
            actions: ConnectionsActions(
                open: open,
                act: act,
                add: addByAddress,
                primeLocalNetwork: model.primeLocalNetwork,
                refresh: refresh,
                rescan: model.startScan,
                openExternal: openExternal
            )
        )
        .onAppear { model.pageAppeared(.connections) }
        .onDisappear { model.pageDisappeared(.connections) }
    }

    private func open(_ page: Page) {
        navigation.send(.show(page, in: .connections))
    }

    private func openExternal(_ url: URL?) {
        guard let url else { return }
        openURL(url)
    }

    private func act(_ action: ConnectionRowAction) {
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
    var scrollToTopToken = 0
    let actions: ConnectionsActions

    var body: some View {
        content
            .modifier(RefreshableWhenPrimed(enabled: state.scanEnabled, action: actions.refresh))
            .background(DishTheme.background)
            .navigationTitle(state.title)
            .navigationBarTitleDisplayMode(titleDisplayMode)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(state.scan, systemImage: DishSymbol.rescan, action: actions.rescan)
                        .disabled(!state.scanEnabled)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(state.add, systemImage: DishSymbol.add, action: actions.add)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch state.content {
        case let .list(list):
            ConnectionsCardList(
                state: list,
                networkBanner: state.networkBanner,
                pageInset: pageInset,
                shown: selection?.wrappedValue,
                showsDisclosure: layout == .stack,
                scrollToTopToken: scrollToTopToken,
                actions: actions
            )
        }
    }
}

/// Fluid card list for denied/primer cards, empty card, PAIRED, FOUND ON, Moonlight hosts, and footnote.
private struct ConnectionsCardList: View {
    let state: ConnectionsListState
    let networkBanner: NetworkBannerState?
    let pageInset: CGFloat
    let shown: Page?
    let showsDisclosure: Bool
    let scrollToTopToken: Int
    let actions: ConnectionsActions

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DishSpace.cardGap) {
                    if let banner = networkBanner {
                        ErrorBanner(tone: banner.tone, title: banner.title, detail: banner.detail)
                            .padding(.bottom, DishSpace.s2)
                    }
                    if let denied = state.denied {
                        BlockerCard(
                            symbol: "wifi.slash",
                            title: denied.title,
                            bodyText: denied.body,
                            actionTitle: denied.openSettings,
                            caption: denied.caption,
                            action: settingsAction(for: denied.settingsURL),
                            secondaryTitle: state.customConnection,
                            secondaryAction: actions.add
                        )
                        .padding(.bottom, DishSpace.s2)
                    }
                    if let primer = state.primer {
                        ConnectionsPrimerCard(
                            state: primer,
                            continueAction: actions.primeLocalNetwork,
                            customAction: actions.add
                        )
                        .padding(.bottom, DishSpace.s2)
                    }
                    if let empty = state.empty {
                        ConnectionsEmptyCanvas(state: empty, openSatellite: actions.openExternal)
                    }
                    if let paired = state.paired {
                        SectionEyebrow(title: paired.title, color: DishTheme.muted)
                        ForEach(paired.cards) { card in
                            PcCardView(
                                state: card,
                                selected: isCardSelected(card.page, shown: shown),
                                showsDisclosure: showsDisclosure,
                                open: actions.open,
                                act: actions.act
                            ) { liveCard in
                                PcLiveOnlineStatusLabel(connectionId: liveCard.id, font: DishFont.body, color: liveCard.statusColor)
                            }
                            .equatable()
                        }
                    }
                    if let found = state.found {
                        FoundHeader(state: found)
                            .padding(.top, sectionTopPadding(hasAbove: state.paired != nil))
                        if let idle = found.idle {
                            FoundIdlePrompt(state: idle, openExternal: actions.openExternal)
                        } else {
                            ForEach(found.cards) { card in
                                PcCardView(state: card, showsDisclosure: showsDisclosure, open: actions.open, act: actions.act)
                                    .equatable()
                            }
                        }
                    }
                    if state.showsFootnote {
                        ConnectionsLegacyFootnote(
                            footnote: state.footnote,
                            getSatellite: state.getSatellite,
                            openExternal: actions.openExternal
                        )
                        .padding(.top, DishSpace.s2)
                    }
                }
                .padding(pageInset)
                .frame(maxWidth: DishSize.contentMaxReading)
                .frame(maxWidth: .infinity)
                .background(alignment: .top) { ScrollTopAnchorView() }
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .onChange(of: scrollToTopToken) { _, _ in
                withAnimation { proxy.scrollTo(ScrollTopAnchor.top, anchor: .top) }
            }
        }
    }

    private func sectionTopPadding(hasAbove: Bool) -> CGFloat {
        hasAbove ? DishSpace.s2 : 0
    }

    private func settingsAction(for url: URL?) -> (@MainActor () -> Void)? {
        guard let url else { return nil }
        return { actions.openExternal(url) }
    }
}

private struct FoundIdlePrompt: View {
    let state: FoundIdleState
    let openExternal: @MainActor (URL?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Text(state.message)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
            Button(action: openSatellite) {
                Label(state.getSatellite.title, systemImage: DishSymbol.external)
            }
            .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
        }
    }

    private func openSatellite() {
        openExternal(state.getSatellite.url)
    }
}

private struct ConnectionsLegacyFootnote: View {
    let footnote: String
    let getSatellite: PageLink
    let openExternal: @MainActor (URL?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            Text(footnote)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
            Button(action: openSatellite) {
                Label(getSatellite.title, systemImage: DishSymbol.external)
            }
            .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
        }
    }

    private func openSatellite() {
        openExternal(getSatellite.url)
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
                    .controlSize(.small)
                Text(searching).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
        }
    }
}

/// D-84.4 unboxed 0-PC discovery canvas rendered directly on calm `background`;
/// toolbar owns `Scan again` + `Custom connection`.
private struct ConnectionsEmptyCanvas: View {
    let state: ConnectionsEmptyState
    let openSatellite: @MainActor (URL?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            HStack(spacing: DishSpace.s5) {
                RowGlyph(symbol: satelliteSymbol)
                HStack(spacing: DishSpace.s3) {
                    if state.scanning {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(state.title)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.onSurface)
                }
            }
            Text(state.body)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
            Button(action: openSatelliteLink) {
                Label(state.getSatellite.title, systemImage: DishSymbol.external)
            }
            .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
        }
        .padding(.vertical, DishSpace.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openSatelliteLink() {
        openSatellite(state.getSatellite.url)
    }
}

/// Inline explain-then-ask Local Network primer card on Connections before priming.
private struct ConnectionsPrimerCard: View {
    let state: ConnectionsPrimerState
    let continueAction: @MainActor () -> Void
    let customAction: @MainActor () -> Void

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
            VStack(spacing: DishSpace.s4) {
                Button(state.continueTitle, action: continueAction)
                    .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                Button(state.customConnectionTitle, action: customAction)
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
