// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Both PC inventories and `PcDetailPage` share connection/power action dispatch.
@MainActor
struct ConnectionActionRouter {
    let connectionsStore: ConnectionsStore
    let playStore: PlaySessionStore
    let diagnosticsStore: DiagnosticsStore?
    let navigation: NavigationStore
    let open: (Page) -> Void
    let openURL: OpenURLAction

    init(
        connectionsStore: ConnectionsStore,
        playStore: PlaySessionStore,
        diagnosticsStore: DiagnosticsStore? = nil,
        navigation: NavigationStore,
        open: @escaping (Page) -> Void,
        openURL: OpenURLAction
    ) {
        self.connectionsStore = connectionsStore
        self.playStore = playStore
        self.diagnosticsStore = diagnosticsStore
        self.navigation = navigation
        self.open = open
        self.openURL = openURL
    }

    func perform(_ action: ConnectionRowAction) {
        switch action {
        case let .open(id): open(.pcDetail(id: id))
        case let .pair(serverId): navigation.send(.openSheet(.pair(serverId: serverId)))
        case let .connect(id): connectionsStore.connect(id)
        case let .reconnect(id): connectionsStore.reconnect(id)
        case let .cancel(id): connectionsStore.disconnect(id)
        case let .disconnect(id): connectionsStore.disconnect(id)
        case let .forget(id): connectionsStore.forget(id)
        case let .openMouse(id):
            playStore.openMouse(for: id)
            navigation.send(.openPlay(.mouse))
        case .updateDish:
            if let url = DishLinks.website {
                openURL(url)
            }
        }
    }

    func performPc(_ action: PcAction, id: String) {
        switch action {
        case .editAddress: openEditAddress(id: id)
        case .copyAddress: copyAddress(id: id)
        case .repair: navigation.send(.openSheet(.pair(serverId: id)))
        case .cancelPairing: connectionsStore.cancelPairing(id)
        case .connect: connectionsStore.connect(id)
        case .reconnect: connectionsStore.reconnect(id)
        case .cancel: connectionsStore.disconnect(id)
        case .disconnect: connectionsStore.disconnect(id)
        case .openMouse:
            playStore.openMouse(for: id)
            navigation.send(.openPlay(.mouse))
        case .wakePc: connectionsStore.wakePc(id)
        case .sleepPc: connectionsStore.sleepPc(id)
        }
    }

    /// Scrubs all stale pages for this PC across every tab before forgetting (`NAV-IOS-13`).
    func forgetPc(id: String) {
        navigation.send(.removePagesForConnection(id: id))
        connectionsStore.forget(id)
    }

    private func copyAddress(id: String) {
        guard let address = connectionsStore.connectionAddressInfo(id: id)?.address else { return }
        diagnosticsStore?.copyToPasteboard(address)
    }

    private func openEditAddress(id: String) {
        guard let info = connectionsStore.connectionAddressInfo(id: id) else { return }
        let transport: CustomConnectionTransport = info.kind == .moonlight ? .moonlight : .satellite
        let prefill = CustomConnectionPrefill(
            transport: transport,
            address: info.address,
            udpPort: info.udpPort,
            editingConnectionId: id
        )
        navigation.send(.openSheet(.addByAddressPrefilled(prefill)))
    }
}
