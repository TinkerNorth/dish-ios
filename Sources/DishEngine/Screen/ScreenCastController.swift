// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Owns preferred Cast destination selection, Chromecast receiver telemetry HUD
/// overlay mode, 2 s Cast target discovery polling, and 404 target eviction.
@MainActor
@Observable
package final class ScreenCastController {
    package private(set) var preferredDestinationByPc: [String: String] = [:]
    package private(set) var castOverlayModeByPc: [String: CastOverlayMode] = [:]

    @ObservationIgnored private let restGateway: any ScreenRestGateway
    @ObservationIgnored private var targetPollTasks: [String: Task<Void, Never>] = [:]

    package init(restGateway: any ScreenRestGateway) {
        self.restGateway = restGateway
    }

    package func setPreferredDestination(_ target: String, on pcId: String) {
        preferredDestinationByPc[pcId] = target
    }

    package func preferredDestination(for pcId: String) -> String? {
        preferredDestinationByPc[pcId]
    }

    @discardableResult
    package func setCastOverlayMode(_ mode: CastOverlayMode, on pcId: String) async -> Bool {
        castOverlayModeByPc[pcId] = mode
        return await restGateway.setCastOverlayMode(mode, on: pcId)
    }

    package func startTargetPolling(
        for pcId: String,
        onUpdate: @escaping @MainActor (ScreenTargetsResponse) -> Void
    ) {
        cancelTargetPolling(for: pcId)
        targetPollTasks[pcId] = restGateway.startScreenTargetsPolling(for: pcId, onUpdate: onUpdate)
    }

    package func cancelTargetPolling(for pcId: String) {
        targetPollTasks.removeValue(forKey: pcId)?.cancel()
    }

    package func cancelAllTargetPolling() {
        for task in targetPollTasks.values {
            task.cancel()
        }
        targetPollTasks.removeAll()
    }

    package func evictDeadTarget(
        _ deadId: String,
        for pcId: String,
        onRefreshed: @escaping @MainActor (ScreenTargetsResponse) -> Void
    ) {
        guard !deadId.isEmpty else { return }
        if preferredDestinationByPc[pcId] == deadId {
            preferredDestinationByPc[pcId] = "self"
        }
        Task { [weak self] in
            guard let self else { return }
            let refreshed = await restGateway.fetchScreenTargets(for: pcId)
            onRefreshed(refreshed)
        }
    }
}
