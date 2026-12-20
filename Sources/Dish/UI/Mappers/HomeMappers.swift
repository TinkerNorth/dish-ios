// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Toolbar `+` menu options on Home when 1+ PCs exist (D-84.3).
struct HomeConnectionsMenuState: Equatable {
    let manageTitle: String
    let customTitle: String
}

/// Dish 1.0 Home tab state (D-62, D-63, D-80): explicit 2-column fluid grid
/// gated by the Content-Space Grid Law (`availableWidth >= 2 * 328 + 12 = 668 pt`),
/// compact inline navigation title below 480 pt height, and live NWPathMonitor banner.
struct HomePageState: Equatable {
    let title: String
    let twoColumns: Bool
    let pageInset: CGFloat
    let titleDisplayMode: NavigationBarItem.TitleDisplayMode
    let networkBanner: NetworkBannerState?
    let denied: NetworkDeniedState?
    let controllersTitle: String
    let controllerCards: [ControllerCardState]
    let emptyControllers: EmptyControllerCardState?
    let adapter: AdapterNoteState?
    let pcsTitle: String
    let pcCards: [PcCardState]
    let emptyPCs: EmptyPcCardState?
    let scanning: Bool
    let needsLocalNetworkPrimer: Bool
    let localNetworkDenied: Bool
    let canRefresh: Bool
    let manageConnectionsTitle: String?
    let connectionsMenu: HomeConnectionsMenuState?
    let addControllerTitle: String?
    let addPCTitle: String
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
    pads: [PadDiagnostics] = [],
    settingsURL: URL? = nil,
    window: WindowFacts = .phone,
    words: L10n = .app
) -> HomePageState {
    DishSignpost.interval("Mapper.homePageState") {
        buildHomePageState(
            controllers: controllers,
            connections: connections,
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
    pads: [PadDiagnostics],
    settingsURL: URL?,
    window: WindowFacts,
    words: L10n
) -> HomePageState {
    let padListed = controllers.controllers.contains { $0.link != .onScreen }
    let controllerCards = controllers.controllers.map {
        controllerCardState($0, apply: controllers.apply, paired: connections.paired, pads: pads, port: controllers.port, words: words)
    }
    let pairedCards = connections.paired.map { pcCardState($0, now: connections.now, paired: true, words: words) }
    let foundCards = connections.found.map { pcCardState($0, now: connections.now, paired: false, words: words) }
    let allPCs = pairedCards + foundCards
    let localNetworkDenied = connections.localNetwork == .denied
    let needsLocalNetworkPrimer = !connections.localNetworkPrimed && !localNetworkDenied
    let scanning = allPCs.isEmpty && connections.scanning && connections.localNetworkPrimed && !localNetworkDenied
    let denied = localNetworkDenied && !allPCs.isEmpty ? networkDenied(settingsURL: settingsURL, words: words) : nil
    let emptyPCs = allPCs.isEmpty ? emptyPcCardState(
        scanning: scanning,
        needsLocalNetworkPrimer: needsLocalNetworkPrimer,
        localNetworkDenied: localNetworkDenied,
        settingsURL: settingsURL,
        words: words
    ) : nil
    let pageInset = window.pageInset
    return HomePageState(
        title: tabTitle(.home, words: words),
        twoColumns: homeUsesTwoColumns(containerWidth: window.widthPoints, pageInset: pageInset),
        pageInset: pageInset,
        titleDisplayMode: rootTitleDisplayMode(compactHeight: window.isCompactHeight),
        networkBanner: networkBannerState(connections.networkPath, words: words),
        denied: denied,
        controllersTitle: words.controllers,
        controllerCards: controllerCards,
        emptyControllers: controllerCards.isEmpty ? emptyControllerCardState(words: words) : nil,
        adapter: padListed ? nil : adapterNote(port: controllers.port, words: words),
        pcsTitle: words.pcs,
        pcCards: allPCs,
        emptyPCs: emptyPCs,
        scanning: scanning,
        needsLocalNetworkPrimer: needsLocalNetworkPrimer,
        localNetworkDenied: localNetworkDenied,
        canRefresh: !needsLocalNetworkPrimer && !localNetworkDenied,
        manageConnectionsTitle: allPCs.isEmpty ? nil : words.manageConnections,
        connectionsMenu: allPCs.isEmpty ? nil : HomeConnectionsMenuState(
            manageTitle: words.manageConnections,
            customTitle: words.customConnection
        ),
        addControllerTitle: controllerCards.isEmpty ? nil : words.addAController,
        addPCTitle: words.addAConnection
    )
}
