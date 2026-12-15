// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import Foundation

/// Where an App Intent lands in the running app. The scene builds it over
/// its navigation and its model's paired PCs and live sessions and hands it
/// to App Intents; an intent posts a navigation event or queries status
/// through it. The engine knows nothing of App Intents.
@MainActor
final class IntentRouter {
    private let send: (NavigationEvent) -> Void
    private let paired: () -> [ConnectionFact]
    private let currentSessions: () -> [SessionFact]
    private let stopAllStreaming: () -> Int
    private var registered = false

    init(
        send: @escaping (NavigationEvent) -> Void,
        paired: @escaping () -> [ConnectionFact],
        sessions: @escaping () -> [SessionFact] = { [] },
        stopStreaming: @escaping () -> Int = { 0 }
    ) {
        self.send = send
        self.paired = paired
        currentSessions = sessions
        stopAllStreaming = stopStreaming
    }

    /// Hands this router to App Intents through `add`, once. An intent
    /// resolves its router as it starts, and a registration made while it
    /// runs takes that one away, so the intent traps.
    func register(with add: (IntentRouter) -> Void) {
        guard !registered else { return }
        registered = true
        add(self)
    }

    func post(_ event: NavigationEvent) {
        send(event)
    }

    /// The paired PCs, as Connect to PC and Spotlight offer them.
    var pcs: [PCEntity] {
        paired().map(pcEntity)
    }

    /// Active, reconnecting, or troubled sessions for status reporting.
    var sessions: [SessionFact] {
        currentSessions()
    }

    /// Disconnects all active sessions and returns how many were stopped.
    func stopStreaming() -> Int {
        stopAllStreaming()
    }
}

/// A paired PC as App Intents and Spotlight name it: its name, or its address
/// when it never advertised one, as its Connections card does.
func pcEntity(_ connection: ConnectionFact) -> PCEntity {
    PCEntity(id: connection.id, name: connectionTitle(connection), address: connection.address)
}
