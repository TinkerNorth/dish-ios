// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// Calm structural key for paired PC exports (CoreSpotlight, Quick Actions, App Shortcuts).
/// Tracks coarse `stateRank` so online/offline transitions refresh Quick Actions
/// without subscribing to 1 Hz RTT latency ticks (`D-82`).
struct PairedExportEntry: Equatable {
    let id: String
    let name: String
    let address: String
    let kind: ConnectionKind
    let stateRank: Int
}

struct QueuedExternalPlan {
    let plan: DishURLPlan
    let isDim: Bool
}

/// A touch anywhere: the count starts over, and a dimmed screen wakes.
@MainActor
func touched(_ connections: ConnectionsStore, _ navigation: NavigationStore) {
    connections.touched()
    if navigation.state.dimmed {
        navigation.send(.wake)
    }
}

/// The device the engine names itself for when the person gave it no name.
func deviceKind(_ idiom: DeviceIdiom) -> DeviceKind {
    switch idiom {
    case .phone: .phone
    case .pad: .pad
    }
}

/// The website's controller data over HTTPS, the one server of
/// TinkerNorth's the app asks anything of.
func liveControllerDbGateway() -> any ControllerDbGateway {
    guard let base = URL(string: ControllerDbSchedule.baseURLString) else { return OfflineControllerDbGateway() }
    return ControllerDbHTTPClient(base: base)
}

@MainActor
func makeNavigationStore(container: AppContainer) -> NavigationStore {
    let connections = container.connectionsStore
    let controllers = container.controllersStore
    let play = container.playStore
    return NavigationStore(
        onboarding: container.onboarding,
        startSetup: { controllers.startSetup(setupStart($0)) },
        endSetup: controllers.endSetup,
        startPlay: play.openPlay,
        endPlay: play.closePlay,
        beginPairing: { connections.beginPairing(serverId: $0) },
        cancelPairing: connections.cancelPairing,
        cancelCustomConnection: connections.cancelCustomConnection,
        connect: connections.connect,
        learned: TipKitTips.learned
    )
}

@MainActor
func makeIntentRouter(container: AppContainer, navigation: NavigationStore) -> IntentRouter {
    let connections = container.connectionsStore
    return IntentRouter(
        send: { navigation.send($0) },
        paired: { connections.pairedConnectionsWithoutLatency },
        sessions: { connections.sessionFacts.sessions },
        stopStreaming: {
            let count = connections.disconnectAllSessions()
            navigation.send(.closePlay)
            return count
        }
    )
}
