// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Dish 1.0 Home tab state (D-62, D-63): 2-column fluid grid on regular iPad
/// widths, single column on compact phones, with live NWPathMonitor banner.
struct HomePageState: Equatable {
    let title: String
    let twoColumns: Bool
    let networkBanner: NetworkBannerState?
    let denied: NetworkDeniedState?
    let controllersTitle: String
    let controllerCards: [ControllerCardState]
    let emptyControllers: EmptyControllerCardState?
    let adapter: AdapterNoteState?
    let pcsTitle: String
    let pcCards: [PcCardState]
    let emptyPCs: EmptyPcCardState?
    let addControllerTitle: String
    let addPCTitle: String
}

func homePageState(
    controllers: ControllersFacts,
    connections: ConnectionsFacts,
    pads: [PadDiagnostics] = [],
    settingsURL: URL? = nil,
    window: WindowFacts = .phone,
    words: L10n = .app
) -> HomePageState {
    let padListed = controllers.controllers.contains { $0.link != .onScreen }
    let controllerCards = controllers.controllers.map {
        controllerCardState($0, apply: controllers.apply, paired: connections.paired, pads: pads, port: controllers.port, words: words)
    }
    let pairedCards = connections.paired.map { pcCardState($0, now: connections.now, paired: true, words: words) }
    let foundCards = connections.found.map { pcCardState($0, now: connections.now, paired: false, words: words) }
    let allPCs = pairedCards + foundCards
    let denied: NetworkDeniedState? = if case .denied = connections.localNetwork {
        NetworkDeniedState(
            title: words.cantSeeYourNetwork,
            body: words.cantSeeYourNetworkBody,
            openSettings: words.openSettings,
            settingsURL: settingsURL,
            caption: words.localNetworkSettingsPath
        )
    } else {
        nil
    }
    return HomePageState(
        title: tabTitle(.home, words: words),
        twoColumns: window.width == .regular,
        networkBanner: networkBannerState(connections.networkPath, words: words),
        denied: denied,
        controllersTitle: words.controllers,
        controllerCards: controllerCards,
        emptyControllers: controllerCards.isEmpty ? emptyControllerCardState(words: words) : nil,
        adapter: padListed ? nil : adapterNote(port: controllers.port, words: words),
        pcsTitle: words.connections,
        pcCards: allPCs,
        emptyPCs: allPCs.isEmpty ? emptyPcCardState(words: words) : nil,
        addControllerTitle: words.addAController,
        addPCTitle: words.addAPCByAddress
    )
}
