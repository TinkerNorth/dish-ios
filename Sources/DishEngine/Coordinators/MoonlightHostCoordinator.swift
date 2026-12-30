// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator of the Moonlight hosts as the pages
/// manage them: what a host's row does (pair, disconnect, quit its app,
/// forget), the app picked for it, the hosts' facts, and what the Moonlight
/// manager reports back to the rest of the engine.
@MainActor
package final class MoonlightHostCoordinator {
    private let lastEventSource = StateSource<MoonlightConnectionEvent?>(initial: nil)

    private let network: NetworkStack
    private let screen: ScreenSessionManager
    private let pairing: PairingCoordinator
    private let routes: PadRoutingCoordinator
    private var hooks = Hooks()

    struct Hooks {
        var onPoolChanged: (@MainActor () -> Void)?
        var onResolveLaunch: (@MainActor (String, String) -> (MoonlightStreamConfig, Bool, Bool))?
        var onClearLiveSessionOverrides: (@MainActor (String) -> Void)?
        var onForgetHost: (@MainActor (String) -> Void)?
    }

    package init(network: NetworkStack, screen: ScreenSessionManager, pairing: PairingCoordinator, routes: PadRoutingCoordinator) {
        self.network = network
        self.screen = screen
        self.pairing = pairing
        self.routes = routes
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    /// Takes the Moonlight manager's reports: its events, its pool's changes,
    /// its question for a stream's settings and its picture opening or closing.
    func wireMoonlight() {
        network.moonlight.onEvent = { [weak self] event in
            self?.lastEventSource.setState(event)
            self?.pairing.handleMoonlight(event)
        }
        network.moonlight.onPoolChanged = { [weak self] in self?.hooks.onPoolChanged?() }
        network.moonlight.resolveStreamConfig = { [weak self] hostId, appId in
            guard let self, let resolved = hooks.onResolveLaunch?(hostId, appId) else {
                return (MoonlightStreamConfig(), false, false)
            }
            return resolved
        }
        network.moonlight.onVideoSurfaceEvent = { [weak self] opened, hostId in
            guard let self else { return }
            if opened {
                screen.emitEvent(.openPictureSurface(pcId: hostId))
            } else {
                hooks.onClearLiveSessionOverrides?(hostId)
                screen.emitEvent(.closePictureSurface(pcId: hostId))
            }
        }
    }

    var lastEvent: MoonlightConnectionEvent? {
        lastEventSource.state
    }

    var facts: MoonlightFacts {
        let moonlight = network.moonlight
        return MoonlightFacts(
            hosts: network.hub.connections.filter { $0.kind == .moonlight },
            discovered: moonlight.discoveredHosts,
            scanning: moonlight.isScanning || moonlight.isContinuousDiscoveryActive,
            pairingInFlight: moonlight.pairingInFlight,
            phases: moonlight.connections.mapValues(\.phase),
            apps: moonlight.hostApps,
            pickedApps: Dictionary(uniqueKeysWithValues: moonlight.rememberedHosts.map { ($0.id, $0.lastAppId) }),
            pin: pairing.moonlightPin,
            lastEvent: lastEvent
        )
    }

    func perform(_ action: MoonlightRowAction, hostId: String) {
        switch action {
        case .pair, .rePair: pairing.pairMoonlight(hostId)
        case .disconnect: disconnect(hostId)
        case .reconnect, .startSession, .retry: network.moonlight.retrySessions(hostId: hostId)
        case .quitApp: quitApp(hostId)
        }
    }

    func disconnect(_ hostId: String) {
        network.moonlight.disconnect(hostId: hostId, suppressAutoReconnect: true)
    }

    func forget(_ hostId: String) {
        hooks.onForgetHost?(hostId)
        network.hub.forgetBindings(of: hostId)
        network.moonlight.forget(hostId: hostId)
        routes.refresh()
    }

    func setApp(_ hostId: String, appId: String, appName: String) {
        network.moonlight.rememberApp(hostId: hostId, appId: appId, appName: appName)
    }

    func pickApp(_ hostId: String, appId: String) {
        let title = network.moonlight.hostApps[hostId]?.first { $0.id == appId }?.title ?? ""
        setApp(hostId, appId: appId, appName: title)
    }

    private func quitApp(_ hostId: String) {
        guard let host = network.moonlight.hostFor(hostId) else { return }
        network.moonlight.quitHostApp(host)
    }
}
