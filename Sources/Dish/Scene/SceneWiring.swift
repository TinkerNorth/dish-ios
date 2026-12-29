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
func touched(_ model: AppModel, _ navigation: NavigationStore) {
    model.touched()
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
func makeNavigationStore(model: AppModel) -> NavigationStore {
    NavigationStore(
        onboarding: model.onboarding,
        startSetup: { model.startSetup(setupStart($0)) },
        endSetup: model.endSetup,
        startPlay: model.openPlay,
        endPlay: model.closePlay,
        beginPairing: { model.beginPairing(serverId: $0) },
        cancelPairing: model.cancelPairing,
        cancelCustomConnection: model.cancelCustomConnection,
        connect: model.connect,
        learned: TipKitTips.learned
    )
}

@MainActor
func makeIntentRouter(model: AppModel, navigation: NavigationStore) -> IntentRouter {
    IntentRouter(
        send: { navigation.send($0) },
        paired: { model.pairedConnectionsWithoutLatency },
        sessions: { model.sessionFacts.sessions },
        stopStreaming: {
            let count = model.disconnectAllSessions()
            navigation.send(.closePlay)
            return count
        }
    )
}
