// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Continuous foreground discovery lifecycle and manual scans (D-83):
/// pauses automatically during active streaming sessions outside Connections/Setup,
/// whenever OLED DimCover or PlayCover is presented, on background/inactive, or when
/// Local Network permission is denied or not yet primed.
package extension AppModel {

    internal var hasActiveStreamingSession: Bool {
        network.hub.connectionsWithoutLatency.contains { row in
            switch row.kind {
            case .satellite, .bluetooth:
                !row.boundSlotIds.isEmpty && sessionIsUp(row.live)
            case .moonlight:
                row.live == .connected
            }
        }
    }

    private var isOnDiscoverySurface: Bool {
        !visiblePages.isDisjoint(with: [.connections, .setupPickPC, .editBinding]) || setup?.step == .pickPC
    }

    private var isDimOrPlayPresented: Bool {
        visiblePages.contains(.dim)
            || isDimCoverActive
            || playSource.state != nil
            || isPlayCoverActive
            || visiblePages.contains(.play)
    }

    private var isSetupCoveringDiscovery: Bool {
        guard let setup else { return false }
        return setup.step != .pickPC && !visiblePages.contains(.setupPickPC)
    }

    private var shouldRunContinuousDiscovery: Bool {
        guard isSceneActive, onboarding.state.localNetworkPrimed, localNetwork.status != .denied, !isDimOrPlayPresented,
              !isSetupCoveringDiscovery else { return false }
        return !hasActiveStreamingSession || isOnDiscoverySurface
    }

    func setDimCoverActive(_ active: Bool) {
        guard isDimCoverActive != active else { return }
        isDimCoverActive = active
        syncContinuousDiscovery()
    }

    func setPlayCoverActive(_ active: Bool) {
        guard isPlayCoverActive != active else { return }
        isPlayCoverActive = active
        syncContinuousDiscovery()
    }

    /// Watches Local Network gate, onboarding primer, covers, and streaming status so continuous
    /// foreground discovery pauses/resumes cleanly on every transition.
    internal func observeDiscoveryGate() {
        withObservationTracking {
            _ = onboarding.state.localNetworkPrimed
            _ = localNetwork.status
            _ = isSceneActive
            _ = isDimOrPlayPresented
            _ = isSetupCoveringDiscovery
            _ = hasActiveStreamingSession
            _ = isOnDiscoverySurface
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                syncContinuousDiscovery()
                observeDiscoveryGate()
            }
        }
    }

    internal func syncContinuousDiscovery() {
        syncDiagnosticsRunning()
        if shouldRunContinuousDiscovery {
            network.wifi.startContinuousDiscovery()
            network.moonlight.startContinuousDiscovery()
        } else {
            network.wifi.stopContinuousDiscovery()
            network.moonlight.stopContinuousDiscovery()
            if !isSceneActive || isDimOrPlayPresented || localNetwork.status == .denied {
                network.moonlight.cancelScan()
            }
        }
    }

    internal var isScanningOrDiscovering: Bool {
        network.wifi.isScanning
            || network.wifi.isContinuousDiscoveryActive
            || network.moonlight.isScanning
            || network.moonlight.isContinuousDiscoveryActive
    }

    /// Calm gate for user-initiated Local Network scans (`D-67`, `D-83.1`) that
    /// avoids subscribing scene commands to 1 Hz `connectionsFacts` ticks (`D-82`).
    var canScanLocalNetwork: Bool {
        onboarding.state.localNetworkPrimed && localNetwork.status != .denied
    }

    // MARK: - Discovery Intents

    /// Inline primer Continue on Home/Connections/Setup: marks Local Network primed, asks OS once,
    /// reconnects remembered satellites, and starts continuous discovery when allowed.
    func primeLocalNetwork() {
        onboarding.markLocalNetworkPrimed()
        localNetwork.ask()
        network.wifi.autoReconnectAll()
        network.moonlight.startDiscovery()
        syncContinuousDiscovery()
    }

    /// The person's own scan: it may raise iOS's Local Network question,
    /// which they asked for, so it needs no more explaining.
    func startScan() {
        let wasPrimed = onboarding.state.localNetworkPrimed
        onboarding.markLocalNetworkPrimed()
        localNetwork.scan()
        if !wasPrimed {
            network.wifi.autoReconnectAll()
        }
        network.wifi.restartContinuousDiscoveryIfActive()
        network.moonlight.startDiscovery()
        syncContinuousDiscovery()
    }

    /// The tab's opening scan, held back until the primer has explained the
    /// question it makes iOS ask.
    internal func scanIfPrimed() {
        guard onboarding.state.localNetworkPrimed, !isDimOrPlayPresented, localNetwork.status != .denied else { return }
        syncContinuousDiscovery()
        if !network.wifi.isContinuousDiscoveryActive {
            localNetwork.scan()
        }
        if isSceneActive, !network.moonlight.isContinuousDiscoveryActive {
            network.moonlight.startDiscovery()
        }
    }

    /// Pull to refresh on Connections: the person's own scan, and the wait
    /// until discovery has adopted it, so the spinner stays while it looks.
    func refreshConnections() async {
        startScan()
        while network.wifi.isScanning || network.moonlight.isScanning {
            await nextScanningChange()
        }
    }

    /// Returns once either manager's scanning flag next changes. Observation
    /// calls before the change lands; the caller reads the flags again.
    private func nextScanningChange() async {
        let wifi = network.wifi
        let moonlight = network.moonlight
        await withCheckedContinuation { continuation in
            _ = withObservationTracking {
                (wifi.isScanning, moonlight.isScanning)
            } onChange: {
                continuation.resume()
            }
        }
    }
}
