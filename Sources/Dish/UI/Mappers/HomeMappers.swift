// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

enum HomeTitleMode: Equatable {
    case large
    case inlineLarge
    case inline

    var displayMode: ToolbarTitleDisplayMode {
        switch self {
        case .large: .large
        case .inlineLarge: .inlineLarge
        case .inline: .inline
        }
    }
}

struct HomePageState: Equatable {
    let title: String
    let twoColumns: Bool
    let pageInset: CGFloat
    let titleDisplayMode: HomeTitleMode
    let networkBanner: NetworkBannerState?
    let denied: NetworkDeniedState?
    let playTitle: String
    let playCards: [PlayCardState]
    let controllersTitle: String
    let controllerCards: [ControllerCardState]
    let connectionsTitle: String
    let connectionCards: [PcCardState]
    let bindingsTitle: String
    let addBindingTitle: String?
    let bindingCards: [BindingCardState]
    let emptyBindings: EmptyBindingCardState?
    let canRefresh: Bool
}

/// Minimum clear content canvas width for 2 fluid cards side by side (D-80 Law 1):
/// `2 * cardMinWidth (328) + cardGap (12) = 668 pt`.
let twoColumnMinContentWidth: CGFloat = DishSize.cardMinWidth * 2 + DishSpace.cardGap

/// D-80 Law 1: Content-Space Grid Law.
func gridColumnCount(availableCanvasWidth: CGFloat, maxColumns: Int = 2) -> Int {
    guard maxColumns > 1 else { return 1 }
    let stride = DishSize.cardMinWidth + DishSpace.cardGap
    let raw = Int(floor((availableCanvasWidth + DishSpace.cardGap) / stride))
    return max(1, min(maxColumns, raw))
}

func homeUsesTwoColumns(containerWidth: CGFloat, pageInset: CGFloat) -> Bool {
    let available = min(containerWidth, DishSize.contentMaxGrid) - pageInset * 2
    return gridColumnCount(availableCanvasWidth: available, maxColumns: 2) >= 2
}

/// Resolves Home's live column mode from the measured ScrollView width so opening
/// the iPad sidebar drops cleanly to 1 column instead of crushing cards.
func homeResolvedTwoColumns(measuredWidth: CGFloat, fallback: Bool, pageInset: CGFloat) -> Bool {
    guard measuredWidth > 0 else { return fallback }
    return homeUsesTwoColumns(containerWidth: measuredWidth, pageInset: pageInset)
}

func homePageState(
    controllers: ControllersFacts,
    connections: ConnectionsFacts,
    homeCards: HomePlayCardsFacts,
    forwarding: ForwardingFlags = ForwardingFlags(),
    pads: [PadDiagnostics] = [],
    settingsURL: URL? = nil,
    window: WindowFacts = .phone,
    words: L10n = .app
) -> HomePageState {
    homePageState(
        controllers: controllers,
        connections: connections,
        screen: ScreenPlayFacts(pcs: homeCards.pcs, moonlightAppsByPc: homeCards.moonlightAppsByPc),
        forwarding: forwarding,
        pads: pads,
        settingsURL: settingsURL,
        window: window,
        words: words
    )
}

func homePageState(
    controllers: ControllersFacts,
    connections: ConnectionsFacts,
    screen: ScreenPlayFacts = ScreenPlayFacts(),
    forwarding: ForwardingFlags = ForwardingFlags(),
    pads: [PadDiagnostics] = [],
    settingsURL: URL? = nil,
    window: WindowFacts = .phone,
    words: L10n = .app
) -> HomePageState {
    DishSignpost.interval("Mapper.homePageState") {
        buildHomePageState(
            controllers: controllers,
            connections: connections,
            screen: screen,
            forwarding: forwarding,
            pads: pads,
            settingsURL: settingsURL,
            window: window,
            words: words
        )
    }
}

private func buildHomePageState(
    controllers: ControllersFacts,
    connections: ConnectionsFacts,
    screen: ScreenPlayFacts,
    forwarding: ForwardingFlags,
    pads: [PadDiagnostics],
    settingsURL: URL?,
    window: WindowFacts,
    words: L10n
) -> HomePageState {
    let bindingCards = controllers.controllers.compactMap {
        bindingCardState($0, apply: controllers.apply, paired: connections.paired, pads: pads, forwarding: forwarding, words: words)
    }
    let localNetworkDenied = connections.localNetwork == .denied
    let needsLocalNetworkPrimer = !connections.localNetworkPrimed && !localNetworkDenied
    let denied = localNetworkDenied ? networkDenied(settingsURL: settingsURL, words: words) : nil
    let playCards = homePlayCards(screen: screen, paired: connections.paired, words: words)
    let available = homeControllers(controllers, bindings: bindingCards, words: words)
    let destinations = homeConnections(connections, bindings: bindingCards, words: words)
    let isEmpty = playCards.isEmpty && bindingCards.isEmpty && available.isEmpty && destinations.isEmpty
    let regularTitle: HomeTitleMode = isEmpty ? .large : .inlineLarge
    let pageInset = window.pageInset
    return HomePageState(
        title: tabTitle(.home, words: words),
        twoColumns: homeUsesTwoColumns(containerWidth: window.widthPoints, pageInset: pageInset),
        pageInset: pageInset,
        titleDisplayMode: window.isCompactHeight ? .inline : regularTitle,
        networkBanner: networkBannerState(connections.networkPath, words: words),
        denied: denied,
        playTitle: words.playSection,
        playCards: playCards,
        controllersTitle: words.availableControllers,
        controllerCards: available,
        connectionsTitle: words.availableConnections,
        connectionCards: destinations,
        bindingsTitle: words.activeBindings,
        addBindingTitle: isEmpty ? nil : words.addABinding,
        bindingCards: bindingCards,
        emptyBindings: isEmpty ? emptyBindingCardState(words: words) : nil,
        canRefresh: !needsLocalNetworkPrimer && !localNetworkDenied
    )
}

private func homePlayCards(screen: ScreenPlayFacts, paired: [ConnectionFact], words: L10n) -> [PlayCardState] {
    let byId = Dictionary(uniqueKeysWithValues: paired.map { ($0.id, $0) })
    return screen.pcs
        .filter(\.showsPlayCard)
        .map { playCardState($0, connection: byId[$0.id], words: words) }
}

private func homeControllers(_ facts: ControllersFacts, bindings: [BindingCardState], words: L10n) -> [ControllerCardState] {
    let bound = Set(bindings.map(\.id))
    return facts.controllers.filter { $0.link != .onScreen && !bound.contains($0.id) }
        .sorted { $0.connected && !$1.connected }
        .map { controllerCardState($0, apply: facts.apply, port: facts.port, words: words) }
}

private func homeConnections(_ facts: ConnectionsFacts, bindings: [BindingCardState], words: L10n) -> [PcCardState] {
    let live = Dictionary(grouping: bindings.filter(\.isLiveStreaming), by: \.destinationId)
    let ranked = facts.paired.compactMap { pc -> (pc: ConnectionFact, rank: Int)? in
        switch pc.state {
        case .online:
            guard pc.boundControllerIds.count + pc.otherSlots < pc.maxControllers else { return nil }
            let confirmed = live[pc.id]?.count { pc.boundControllerIds.contains($0.id) } ?? 0
            return (pc, confirmed)
        case .connecting, .unsteady, .offline, .needsPairing:
            return (pc, pc.ready ? 0 : -1)
        }
    }
    return ranked.sorted { $0.rank > $1.rank }
        .map { pcCardState($0.pc, now: facts.now, paired: true, words: words) }
}
