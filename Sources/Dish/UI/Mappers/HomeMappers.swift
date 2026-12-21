// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// D-88 Place 1 Home state: Pure Bindings ONLY (zero Controllers grid, zero PCs grid).
/// Carries calm `N-1` readiness pills (PCs ready while idle, unbound physical pads ready)
/// and the `Bindings` section (`B0` empty card or `BindingCardView` grid).
struct HomePageState: Equatable {
    let title: String
    let twoColumns: Bool
    let pageInset: CGFloat
    let titleDisplayMode: NavigationBarItem.TitleDisplayMode
    let networkBanner: NetworkBannerState?
    let denied: NetworkDeniedState?
    let readinessPills: [ReadinessPillState]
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
    hasLiveSession: Bool = false,
    pads: [PadDiagnostics] = [],
    settingsURL: URL? = nil,
    window: WindowFacts = .phone,
    words: L10n = .app
) -> HomePageState {
    DishSignpost.interval("Mapper.homePageState") {
        buildHomePageState(
            controllers: controllers,
            connections: connections,
            hasLiveSession: hasLiveSession,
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
    hasLiveSession: Bool,
    pads: [PadDiagnostics],
    settingsURL: URL?,
    window: WindowFacts,
    words: L10n
) -> HomePageState {
    let bindingCards = controllers.controllers.compactMap {
        bindingCardState($0, apply: controllers.apply, paired: connections.paired, pads: pads, words: words)
    }
    let localNetworkDenied = connections.localNetwork == .denied
    let needsLocalNetworkPrimer = !connections.localNetworkPrimed && !localNetworkDenied
    let denied = localNetworkDenied ? networkDenied(settingsURL: settingsURL, words: words) : nil
    let readinessPills = homeReadinessPills(
        controllers: controllers.controllers,
        paired: connections.paired,
        hasLiveSession: hasLiveSession,
        words: words
    )
    let pageInset = window.pageInset
    return HomePageState(
        title: tabTitle(.home, words: words),
        twoColumns: homeUsesTwoColumns(containerWidth: window.widthPoints, pageInset: pageInset),
        pageInset: pageInset,
        titleDisplayMode: rootTitleDisplayMode(compactHeight: window.isCompactHeight),
        networkBanner: networkBannerState(connections.networkPath, words: words),
        denied: denied,
        readinessPills: readinessPills,
        bindingsTitle: words.bindings,
        addBindingTitle: bindingCards.isEmpty ? nil : words.addABinding,
        bindingCards: bindingCards,
        emptyBindings: bindingCards.isEmpty ? emptyBindingCardState(words: words) : nil,
        canRefresh: !needsLocalNetworkPrimer && !localNetworkDenied
    )
}

private func homeReadinessPills(
    controllers: [ControllerFact],
    paired: [ConnectionFact],
    hasLiveSession: Bool,
    words: L10n
) -> [ReadinessPillState] {
    var pills: [ReadinessPillState] = []
    if !hasLiveSession {
        let readyPCs = paired.filter { isBindable($0.state) }
        if readyPCs.count == 1, let only = readyPCs.first {
            pills.append(ReadinessPillState(
                id: "ready-pcs",
                symbol: nil,
                mark: .dot(DishTheme.success),
                title: words.readyPC(connectionTitle(only)),
                targetTab: .connections
            ))
        } else if readyPCs.count >= 2 {
            pills.append(ReadinessPillState(
                id: "ready-pcs",
                symbol: nil,
                mark: .dot(DishTheme.success),
                title: words.pcsReady(readyPCs.count),
                targetTab: .connections
            ))
        }
    }
    let unboundPhysical = controllers.count {
        $0.link != .onScreen && $0.connected && $0.supported && $0.destination == nil
    }
    if unboundPhysical > 0 {
        pills.append(ReadinessPillState(
            id: "ready-controllers",
            symbol: "gamecontroller.fill",
            mark: nil,
            title: words.controllersReadyToBind(unboundPhysical),
            targetTab: .controllers
        ))
    }
    return pills
}
