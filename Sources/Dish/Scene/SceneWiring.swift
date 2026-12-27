// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine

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
