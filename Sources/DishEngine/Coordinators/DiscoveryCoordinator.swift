// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// Layer-3 non-`@Observable` coordinator owning D-83 continuous foreground
/// discovery gating, manual LAN scans, pull-to-refresh waiting, and visible
/// page / cover tracking.
@MainActor
package final class DiscoveryCoordinator {
    let isSceneActiveSource = StateSource<Bool>(initial: false)
    let isPlayCoverActiveSource = StateSource<Bool>(initial: false)
    let isDimCoverActiveSource = StateSource<Bool>(initial: false)
    let visiblePagesSource = StateSource<Set<ShownPage>>(initial: [])

    private let onboarding: OnboardingPreferenceStore
    private let localNetwork: any LocalNetworkAccess
    private let network: NetworkStack

    var readPlayScreenActive: (@MainActor () -> Bool)?
    var readSetupState: (@MainActor () -> SetupState?)?
    var onSyncDiagnostics: (@MainActor () -> Void)?

    package init(
        onboarding: OnboardingPreferenceStore,
        localNetwork: any LocalNetworkAccess,
        network: NetworkStack
    ) {
        self.onboarding = onboarding
        self.localNetwork = localNetwork
        self.network = network
    }

    var isSceneActive: Bool {
        get { isSceneActiveSource.state }
        set { isSceneActiveSource.setState(newValue) }
    }

    var isPlayCoverActive: Bool {
        isPlayCoverActiveSource.state
    }

    var isDimCoverActive: Bool {
        isDimCoverActiveSource.state
    }

    var visiblePages: Set<ShownPage> {
        visiblePagesSource.state
    }

    func markPageAppeared(_ page: ShownPage) {
        visiblePagesSource.updateState { $0.union([page]) }
    }

    func markPageDisappeared(_ page: ShownPage) {
        visiblePagesSource.updateState { $0.subtracting([page]) }
    }

    var hasActiveStreamingSession: Bool {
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
        !visiblePages.isDisjoint(with: [.connections, .setupPickPC, .editBinding]) || readSetupState?()?.step == .pickPC
    }

    private var isDimOrPlayPresented: Bool {
        visiblePages.contains(.dim)
            || isDimCoverActive
            || (readPlayScreenActive?() ?? false)
            || isPlayCoverActive
            || visiblePages.contains(.play)
    }

    private var isSetupCoveringDiscovery: Bool {
        guard let setup = readSetupState?() else { return false }
        return setup.step != .pickPC && !visiblePages.contains(.setupPickPC)
    }

    private var shouldRunContinuousDiscovery: Bool {
        guard isSceneActive, onboarding.state.localNetworkPrimed, localNetwork.status != .denied, !isDimOrPlayPresented,
              !isSetupCoveringDiscovery else { return false }
        return !hasActiveStreamingSession || isOnDiscoverySurface
    }

    func setDimCoverActive(_ active: Bool) {
        guard isDimCoverActive != active else { return }
        isDimCoverActiveSource.setState(active)
        syncContinuousDiscovery()
    }

    func setPlayCoverActive(_ active: Bool) {
        guard isPlayCoverActive != active else { return }
        isPlayCoverActiveSource.setState(active)
        syncContinuousDiscovery()
    }

    func observeDiscoveryGate() {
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

    func syncContinuousDiscovery() {
        onSyncDiagnostics?()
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

    var isScanningOrDiscovering: Bool {
        network.wifi.isScanning
            || network.wifi.isContinuousDiscoveryActive
            || network.moonlight.isScanning
            || network.moonlight.isContinuousDiscoveryActive
    }

    var canScanLocalNetwork: Bool {
        onboarding.state.localNetworkPrimed && localNetwork.status != .denied
    }

    func primeLocalNetwork() {
        onboarding.markLocalNetworkPrimed()
        localNetwork.ask()
        network.wifi.autoReconnectAll()
        network.moonlight.startDiscovery()
        syncContinuousDiscovery()
    }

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

    func scanIfPrimed() {
        guard onboarding.state.localNetworkPrimed, !isDimOrPlayPresented, localNetwork.status != .denied else { return }
        syncContinuousDiscovery()
        if !network.wifi.isContinuousDiscoveryActive {
            localNetwork.scan()
        }
        if isSceneActive, !network.moonlight.isContinuousDiscoveryActive {
            network.moonlight.startDiscovery()
        }
    }

    func refreshConnections() async {
        startScan()
        while network.wifi.isScanning || network.moonlight.isScanning {
            await nextScanningChange()
        }
    }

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
