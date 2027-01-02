// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The PC side of the composition root: the satellite pool's manager, the
/// Moonlight hosts' manager and the hub over both, one value, so the root
/// takes the network as one part and a test builds it over a fake LAN, an
/// in-memory key store and a scripted host gateway.
@MainActor
package struct NetworkStack {
    package let wifi: WifiConnectionManager
    package let moonlight: MoonlightConnectionManager
    package let hub: ConnectionHub
    /// The production gateway, handed the identity once the keychain has
    /// minted it; nil over a scripted one.
    let moonlightGateway: MoonlightGateway?
    /// Whether this run's Keychain identity belongs solely to this device.
    let identityStanding: InstallIdentity.Standing

    package init(wifi: WifiConnectionManager, moonlight: MoonlightConnectionManager) {
        self.init(wifi: wifi, moonlight: moonlight, moonlightGateway: nil, identityStanding: .own)
    }

    init(
        wifi: WifiConnectionManager,
        moonlight: MoonlightConnectionManager,
        moonlightGateway: MoonlightGateway?,
        identityStanding: InstallIdentity.Standing = .own
    ) {
        self.wifi = wifi
        self.moonlight = moonlight
        self.moonlightGateway = moonlightGateway
        self.identityStanding = identityStanding
        hub = ConnectionHub(wifi: wifi, moonlight: moonlight)
    }

    /// The store over `defaults` with its keys in `keyStore` and its pins in
    /// `pins`, the live LAN for both kinds of PC, and the name the satellite
    /// shows for this iPhone. The Moonlight hosts share the pin file, under
    /// their own ids.
    package struct Options {
        package let approvalPolling: WifiConnectionManager.ApprovalPolling
        package let discovery: WifiConnectionManager.DiscoveryPaths
        package let liveMoonlightDiscovery: Bool
        package let autoReconnect: Bool

        package init(
            approvalPolling: WifiConnectionManager.ApprovalPolling = .standard,
            discovery: WifiConnectionManager.DiscoveryPaths,
            liveMoonlightDiscovery: Bool = false,
            autoReconnect: Bool = true
        ) {
            self.approvalPolling = approvalPolling
            self.discovery = discovery
            self.liveMoonlightDiscovery = liveMoonlightDiscovery
            self.autoReconnect = autoReconnect
        }

        package static let live = Options(discovery: .live, liveMoonlightDiscovery: true)
        package static let isolated = Options(
            discovery: WifiConnectionManager.DiscoveryPaths {
                WifiConnectionManager.ScanResult(mdns: [], localNetworkDenied: false)
            },
            liveMoonlightDiscovery: false
        )
    }

    package init(
        defaults: UserDefaults,
        keyStore: any KeyStore,
        pins: CertPins,
        identityStore: any InstallIdentityStore = InMemoryInstallIdentityStore(),
        options: Options,
        makeTicker: @escaping TickerFactory,
        deviceName: @escaping @MainActor () -> String
    ) {
        let settled = Self.settleIdentity(
            defaults: defaults,
            keyStore: keyStore,
            identityStore: identityStore,
            liveMoonlightDiscovery: options.liveMoonlightDiscovery
        )
        let effectiveKeyStore = InstallIdentity.effectiveKeyStore(standing: settled.standing, backing: keyStore)
        let store = ConnectionStore(
            defaults: defaults,
            keyStore: effectiveKeyStore,
            pins: pins,
            identityStore: identityStore,
            deviceId: settled.deviceId
        )
        let hostStore = MoonlightHostStore(
            defaults: defaults,
            identityStore: identityStore,
            uniqueId: settled.moonlightUniqueId
        )
        let gateway = MoonlightGateway(identity: nil, pins: pins)
        let moonlight = Self.makeMoonlightManager(
            hostStore: hostStore,
            gateway: gateway,
            liveDiscovery: options.liveMoonlightDiscovery
        )
        self.init(
            wifi: Self.makeWifiManager(
                store: store,
                deviceName: deviceName,
                options: options,
                confirmedPairingKeyIds: settled.confirmedPairingKeyIds,
                makeTicker: makeTicker
            ),
            moonlight: moonlight,
            moonlightGateway: options.liveMoonlightDiscovery ? gateway : nil,
            identityStanding: settled.standing
        )
    }

    private static func makeWifiManager(
        store: ConnectionStore,
        deviceName: @escaping @MainActor () -> String,
        options: Options,
        confirmedPairingKeyIds: Set<String>?,
        makeTicker: @escaping TickerFactory
    ) -> WifiConnectionManager {
        let wifi = WifiConnectionManager(
            store: store,
            deviceName: deviceName,
            approvalPolling: options.approvalPolling,
            discovery: options.discovery,
            confirmedPairingKeyIds: confirmedPairingKeyIds,
            makeTicker: makeTicker
        )
        wifi.reconnectScheduler.autoReconnectEnabled = options.autoReconnect
        return wifi
    }

    private static func settleIdentity(
        defaults: UserDefaults,
        keyStore: any KeyStore,
        identityStore: any InstallIdentityStore,
        liveMoonlightDiscovery: Bool
    ) -> InstallIdentity.Settled {
        InstallIdentity(
            defaults: defaults,
            identityStore: identityStore,
            pairingKeyIds: { keyStore.pairingKeyIds() },
            removePairingKey: { keyStore.removePairingKey(for: $0) },
            hasMoonlightIdentity: { liveMoonlightDiscovery && MoonlightIdentityStore.hasStoredKey() },
            removeMoonlightIdentity: { liveMoonlightDiscovery ? MoonlightIdentityStore.removeStored() : true }
        ).settle()
    }

    private static func makeMoonlightManager(
        hostStore: MoonlightHostStore,
        gateway: MoonlightGateway,
        liveDiscovery: Bool
    ) -> MoonlightConnectionManager {
        guard liveDiscovery else {
            return MoonlightConnectionManager(
                store: hostStore,
                gateway: gateway,
                identity: nil,
                edges: InertMoonlightSessionEdges(),
                discover: { [] },
                continuousDiscover: { _ in WifiConnectionManager.ContinuousDiscoveryHandle(cancel: {}) }
            )
        }
        return MoonlightConnectionManager(
            store: hostStore,
            gateway: gateway,
            identity: nil,
            edges: LiveMoonlightSessionEdges(),
            discover: { await MoonlightDiscovery.discover() },
            continuousDiscover: { onUpdate in
                let browse = MoonlightDiscovery.startContinuous { hosts in
                    Task { @MainActor in
                        onUpdate(hosts)
                    }
                }
                return WifiConnectionManager.ContinuousDiscoveryHandle(cancel: browse.cancel)
            }
        )
    }

    private static let moonlightIdentityQueue = DispatchQueue(
        label: "com.tinkernorth.dish.moonlight-identity",
        qos: .utility
    )

    /// Loads this device's Moonlight identity off the main actor, minting it
    /// on first use, and hands it to the manager and the gateway; suppressed on
    /// `.mixed` standing or over a scripted gateway.
    func mintMoonlightIdentity() {
        guard identityStanding == .own, let gateway = moonlightGateway else { return }
        let manager = moonlight
        Self.moonlightIdentityQueue.async { [weak manager, weak gateway] in
            guard manager != nil, gateway != nil,
                  let identity = MoonlightIdentityStore.loadOrCreate(),
                  let liveManager = manager, let liveGateway = gateway else { return }
            Task { @MainActor in
                liveManager.adoptIdentity(identity)
                liveGateway.adoptIdentity(identity)
            }
        }
    }
}

/// The device Dish runs on, as the scene read it once: the engine imports no
/// UIKit, so the scene hands this over.
package enum DeviceKind: Equatable {
    case phone
    case pad
    case tv
}

/// The name the satellite shows for this device: the one the person gave
/// it, else the model's own name, which iOS reports to every app.
func wireDeviceName(_ stored: String, on kind: DeviceKind = .phone) -> String {
    stored.isEmpty ? unnamedDeviceWireName(kind) : stored
}

/// What the device's name reads to an app without the user-assigned name
/// entitlement; the satellite's operator sees it, never Dish's UI.
func unnamedDeviceWireName(_ kind: DeviceKind) -> String {
    switch kind {
    case .phone: "iPhone"
    case .pad: "iPad"
    case .tv: "Apple TV"
    }
}
