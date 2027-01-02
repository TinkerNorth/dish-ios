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
    package static let targetPollSeconds: TimeInterval = 2

    private struct TargetPoll {
        let ticker: any Ticker
        var request: Task<Void, Never>?
    }

    package private(set) var preferredDestinationByPc: [String: String] = [:]
    package private(set) var castOverlayModeByPc: [String: CastOverlayMode] = [:]

    @ObservationIgnored private let restGateway: any ScreenRestGateway
    @ObservationIgnored private let makeTicker: TickerFactory
    @ObservationIgnored private var targetPolls: [String: TargetPoll] = [:]

    package init(restGateway: any ScreenRestGateway, makeTicker: @escaping TickerFactory) {
        self.restGateway = restGateway
        self.makeTicker = makeTicker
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
        let ticker = makeTicker()
        targetPolls[pcId] = TargetPoll(ticker: ticker)
        askForTargets(of: pcId, then: ticker, onUpdate: onUpdate)
    }

    /// One ask, and the next one `targetPollSeconds` after its answer.
    private func askForTargets(
        of pcId: String,
        then ticker: any Ticker,
        onUpdate: @escaping @MainActor (ScreenTargetsResponse) -> Void
    ) {
        targetPolls[pcId]?.request = Task { [weak self] in
            guard let self else { return }
            let response = await restGateway.fetchScreenTargets(for: pcId)
            guard !Task.isCancelled else { return }
            onUpdate(response)
            guard !Task.isCancelled else { return }
            ticker.start(every: Self.targetPollSeconds) { [weak self, weak ticker] in
                guard let self, let ticker else { return }
                ticker.stop()
                askForTargets(of: pcId, then: ticker, onUpdate: onUpdate)
            }
        }
    }

    package func cancelTargetPolling(for pcId: String) {
        guard let poll = targetPolls.removeValue(forKey: pcId) else { return }
        poll.request?.cancel()
        poll.ticker.stop()
    }

    package func cancelAllTargetPolling() {
        for pcId in Array(targetPolls.keys) {
            cancelTargetPolling(for: pcId)
        }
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
