// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// Optional loopback test harness read strictly when `DishUITests` launches
/// `DishApp` with `DISH_UI_TEST_SATELLITES` set in its process environment.
/// Returns `nil` on every production launch.
struct UITestHarness {
    let defaults: UserDefaults
    let keyStore: any KeyStore
    let pins: CertPins
    let networkOptions: NetworkStack.Options
    let closeWatchSeconds: TimeInterval?
    let overlayHideSeconds: TimeInterval?

    private struct SeedServer: Decodable {
        let name: String
        let ip: String
        let udpPort: Int
        let pairPort: Int
        let httpPort: Int
        let machineId: String
    }

    static func from(environment: [String: String], defaults: UserDefaults) -> UITestHarness? {
        if let raw = environment["DISH_UI_TEST_SATELLITES"],
           let data = raw.data(using: .utf8),
           let seeds = try? JSONDecoder().decode([SeedServer].self, from: data)
        {
            return fromSeededSatellites(seeds, environment: environment, defaults: defaults)
        }
        guard environment["DISH_UI_TEST_PAIRING_KEYS"] != nil
            || environment["DISH_UI_TEST_SUPPRESS_AUTORECONNECT"] == "1" else
        {
            return nil
        }
        return fromPairingKeysOnly(environment: environment, defaults: defaults)
    }

    private static func fromSeededSatellites(
        _ seeds: [SeedServer],
        environment: [String: String],
        defaults: UserDefaults
    ) -> UITestHarness {
        let servers = seeds.map {
            DiscoveredServer(
                name: $0.name,
                ip: $0.ip,
                udpPort: $0.udpPort,
                pairPort: $0.pairPort,
                httpPort: $0.httpPort,
                machineId: $0.machineId,
                source: .mdns
            )
        }
        let testDefaults = makeIsolatedDefaults(environment: environment, argumentSource: defaults)
        let keyStore = parseKeyStore(environment["DISH_UI_TEST_PAIRING_KEYS"])
        let pinFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("dish-ui-test-pins-\(UUID().uuidString).json")
        let discovery = WifiConnectionManager.DiscoveryPaths(
            scan: { WifiConnectionManager.ScanResult(mdns: servers, localNetworkDenied: false) },
            startContinuous: { onUpdate in
                Task { @MainActor in
                    onUpdate(servers, false)
                }
                return WifiConnectionManager.ContinuousDiscoveryHandle(cancel: {})
            }
        )
        return UITestHarness(
            defaults: testDefaults,
            keyStore: keyStore,
            pins: CertPins(file: pinFile),
            networkOptions: NetworkStack.Options(
                approvalPolling: WifiConnectionManager.ApprovalPolling(intervalMs: 250, timeoutMs: 120_000),
                discovery: discovery,
                autoReconnect: environment["DISH_UI_TEST_SUPPRESS_AUTORECONNECT"] != "1"
            ),
            closeWatchSeconds: environment["DISH_UI_TEST_CLOSE_WATCH_SECONDS"].flatMap(TimeInterval.init),
            overlayHideSeconds: environment["DISH_UI_TEST_OVERLAY_HIDE_SECONDS"].flatMap(TimeInterval.init)
        )
    }

    private static func fromPairingKeysOnly(
        environment: [String: String],
        defaults: UserDefaults
    ) -> UITestHarness {
        let testDefaults = makeIsolatedDefaults(environment: environment, argumentSource: defaults)
        let keyStore = parseKeyStore(environment["DISH_UI_TEST_PAIRING_KEYS"])
        let pinFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("dish-ui-test-pins-\(UUID().uuidString).json")
        return UITestHarness(
            defaults: testDefaults,
            keyStore: keyStore,
            pins: CertPins(file: pinFile),
            networkOptions: NetworkStack.Options(
                discovery: .live,
                liveMoonlightDiscovery: true,
                autoReconnect: environment["DISH_UI_TEST_SUPPRESS_AUTORECONNECT"] != "1"
            ),
            closeWatchSeconds: environment["DISH_UI_TEST_CLOSE_WATCH_SECONDS"].flatMap(TimeInterval.init),
            overlayHideSeconds: environment["DISH_UI_TEST_OVERLAY_HIDE_SECONDS"].flatMap(TimeInterval.init)
        )
    }

    private static func makeIsolatedDefaults(
        environment: [String: String],
        argumentSource: UserDefaults
    ) -> UserDefaults {
        let suiteName = "com.tinkernorth.dish.uitest.\(UUID().uuidString)"
        let isolated = UserDefaults(suiteName: suiteName) ?? argumentSource
        let args = argumentSource.volatileDomain(forName: UserDefaults.argumentDomain)
        for (key, value) in args {
            isolated.set(value, forKey: key)
        }
        if let remembered = environment["DISH_UI_TEST_REMEMBERED_WIFI"] {
            isolated.set(Data(remembered.utf8), forKey: "wifi_list")
        }
        return isolated
    }

    private static func parseKeyStore(_ rawKeys: String?) -> InMemoryKeyStore {
        let keyStore = InMemoryKeyStore()
        if let rawKeys,
           let keyData = rawKeys.data(using: .utf8),
           let keys = try? JSONDecoder().decode([String: String].self, from: keyData)
        {
            for (serverId, hex) in keys {
                keyStore.setPairingKeyHex(hex, for: serverId)
            }
        }
        return keyStore
    }

    @MainActor
    func apply(to container: AppContainer) {
        container.screen.enableAudioHardware = false
        if let closeWatchSeconds {
            container.screen.closeAppWatchDuration = closeWatchSeconds
        }
        if let overlayHideSeconds {
            container.playOverlay.autoHideDuration = overlayHideSeconds
        }
    }
}
