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

    package init(wifi: WifiConnectionManager, moonlight: MoonlightConnectionManager) {
        self.init(wifi: wifi, moonlight: moonlight, moonlightGateway: nil)
    }

    init(wifi: WifiConnectionManager, moonlight: MoonlightConnectionManager, moonlightGateway: MoonlightGateway?) {
        self.wifi = wifi
        self.moonlight = moonlight
        self.moonlightGateway = moonlightGateway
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

        package init(
            approvalPolling: WifiConnectionManager.ApprovalPolling = .standard,
            discovery: WifiConnectionManager.DiscoveryPaths,
            liveMoonlightDiscovery: Bool = false
        ) {
            self.approvalPolling = approvalPolling
            self.discovery = discovery
            self.liveMoonlightDiscovery = liveMoonlightDiscovery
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
        options: Options,
        makeTicker: @escaping TickerFactory,
        deviceName: @escaping @MainActor () -> String
    ) {
        let store = ConnectionStore(defaults: defaults, keyStore: keyStore, pins: pins)
        let gateway = MoonlightGateway(identity: nil, pins: pins)
        let moonlight = if options.liveMoonlightDiscovery {
            MoonlightConnectionManager(
                store: MoonlightHostStore(defaults: defaults),
                gateway: gateway,
                identity: nil,
                continuousDiscover: { onUpdate in
                    let browse = MoonlightDiscovery.startContinuous { hosts in
                        Task { @MainActor in
                            onUpdate(hosts)
                        }
                    }
                    return WifiConnectionManager.ContinuousDiscoveryHandle(cancel: browse.cancel)
                }
            )
        } else {
            MoonlightConnectionManager(
                store: MoonlightHostStore(defaults: defaults),
                gateway: gateway,
                identity: nil,
                discover: { [] },
                continuousDiscover: { _ in WifiConnectionManager.ContinuousDiscoveryHandle(cancel: {}) }
            )
        }
        self.init(
            wifi: WifiConnectionManager(
                store: store,
                deviceName: deviceName,
                approvalPolling: options.approvalPolling,
                discovery: options.discovery,
                makeTicker: makeTicker
            ),
            moonlight: moonlight,
            moonlightGateway: options.liveMoonlightDiscovery ? gateway : nil
        )
    }

    private static let moonlightIdentityQueue = DispatchQueue(
        label: "com.tinkernorth.dish.moonlight-identity",
        qos: .utility
    )

    /// Loads this device's Moonlight identity off the main actor, minting it
    /// on first use, and hands it to the manager and the gateway; nothing
    /// over a scripted gateway.
    func mintMoonlightIdentity() {
        guard let gateway = moonlightGateway else { return }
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
