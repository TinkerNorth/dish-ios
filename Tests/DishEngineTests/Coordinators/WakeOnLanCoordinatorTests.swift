// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation
import XCTest
@testable import DishEngine

/// Waking a PC, and telling a PC that speaks two protocols from two PCs, by
/// the coordinator alone: remembered PCs with no socket behind them and a
/// wake sender that records what it was asked.
@MainActor
final class WakeOnLanCoordinatorTests: XCTestCase {

    private static let mac = "AA:BB:CC:DD:EE:FF"

    @MainActor
    private struct Rig {
        let wol: WakeOnLanCoordinator
        let network: NetworkStack
        let quickSettings: StreamQuickSettingsStore
        let sender: FakeWakePacketSender
        let satellite = DiscoveredServer(
            name: "Desk PC",
            ip: "192.168.1.50",
            machineId: "desk-1",
            macAddress: WakeOnLanCoordinatorTests.mac
        )
        let plain = DiscoveredServer(name: "Den PC", ip: "192.168.1.60", machineId: "den-1")

        func remember(_ server: DiscoveredServer) {
            network.wifi.store.remember(server)
            network.wifi.refreshRemembered()
        }

        /// The same PC's Moonlight host, paired.
        func rememberMoonlightPeer() -> MoonlightHost {
            var host = MoonlightHost(name: "Desk PC", address: "192.168.1.50", uniqueId: "ml-desk-1")
            host.macAddress = WakeOnLanCoordinatorTests.mac
            network.moonlight.rememberPaired(host, paired: true, answeredUniqueId: "ml-desk-1")
            return host
        }
    }

    private func makeRig(woke: Bool = true) throws -> Rig {
        let defaults = try TestDefaults.fresh(self)
        let network = TestNetwork.stack(defaults: defaults)
        let quickSettings = StreamQuickSettingsStore(defaults: defaults)
        let sender = FakeWakePacketSender(woke: woke)
        let rig = Rig(
            wol: WakeOnLanCoordinator(network: network, quickSettings: quickSettings, wakeSender: sender),
            network: network,
            quickSettings: quickSettings,
            sender: sender
        )
        rig.remember(rig.satellite)
        rig.remember(rig.plain)
        return rig
    }

    /// Suspends until the set of waking PCs is about to change.
    private func nextChange(ofWakingPcsIn wol: WakeOnLanCoordinator) async {
        await withCheckedContinuation { continuation in
            withObservationTracking {
                _ = wol.wakingPcIdsSource.state
            } onChange: {
                continuation.resume()
            }
        }
    }

    private func untilAwake(_ rig: Rig, _ pcId: String) async {
        while rig.wol.isWakingPc(pcId) {
            await nextChange(ofWakingPcsIn: rig.wol)
        }
    }

    func testOnlyAPCWhoseMACWasLearnedCanBeWoken() throws {
        let rig = try makeRig()

        XCTAssertEqual(rig.wol.pcMacAddress(for: rig.satellite.id), Self.mac)
        XCTAssertTrue(rig.wol.pcHasLearnedMac(for: rig.satellite.id))
        XCTAssertEqual(rig.wol.pcPowerFacts(for: rig.satellite.id), PcPowerFacts(hasLearnedMac: true))
        XCTAssertEqual(rig.wol.pcPowerFacts(for: rig.plain.id), PcPowerFacts())

        rig.wol.wakePc(rig.plain.id)
        rig.wol.wakePc("nobody")

        XCTAssertEqual(rig.wol.wakingPcIds, [])
        XCTAssertEqual(rig.sender.requests, [])
    }

    func testAWakeGoesToTheMACAndTheLastAddressAndThePCIsReachedForOnceItAnswers() async throws {
        let rig = try makeRig()
        var reachedFor: [String] = []
        rig.wol.onConnect = { reachedFor.append($0) }

        rig.wol.wakePc(rig.satellite.id)
        XCTAssertTrue(rig.wol.isWakingPc(rig.satellite.id), "the PC is waking from the press on")
        XCTAssertEqual(rig.wol.pcPowerFacts(for: rig.satellite.id).isWaking, true)
        await untilAwake(rig, rig.satellite.id)

        XCTAssertEqual(rig.sender.requests, [.init(mac: Self.mac, ip: "192.168.1.50")])
        XCTAssertEqual(reachedFor, [rig.satellite.id])
    }

    func testAPCThatDidNotWakeIsNotReachedFor() async throws {
        let rig = try makeRig(woke: false)
        var reachedFor: [String] = []
        var pressed: [String] = []
        rig.wol.onConnect = { reachedFor.append($0) }
        rig.wol.onPressPlayAppTile = { appId, _, _ in pressed.append(appId) }

        rig.wol.wakePc(rig.satellite.id)
        await untilAwake(rig, rig.satellite.id)
        rig.wol.wakeAndPlay(pcId: rig.satellite.id, appId: "steam")
        await untilAwake(rig, rig.satellite.id)

        XCTAssertEqual(rig.sender.requests.count, 2)
        XCTAssertEqual(reachedFor, [])
        XCTAssertEqual(pressed, [])
    }

    func testWakeAndPlayPressesTheTileOnceThePCIsUpAndAtOnceWhereNoMACIsKnown() async throws {
        let rig = try makeRig()
        var pressed: [String] = []
        rig.wol.onPressPlayAppTile = { appId, pcId, staysInView in pressed.append("\(appId) on \(pcId) \(staysInView)") }

        rig.wol.wakeAndPlay(pcId: rig.plain.id, appId: "steam")
        XCTAssertEqual(pressed, ["steam on \(rig.plain.id) false"], "a PC that cannot be woken is tried as it is")
        XCTAssertEqual(rig.sender.requests, [])

        rig.wol.wakeAndPlay(pcId: rig.satellite.id, appId: "hades")
        XCTAssertTrue(rig.wol.isWakingPc(rig.satellite.id))
        XCTAssertEqual(pressed.count, 1, "not before the PC is up")
        await untilAwake(rig, rig.satellite.id)

        XCTAssertEqual(pressed.last, "hades on \(rig.satellite.id) false")
    }

    func testAPCThatSpeaksBothProtocolsIsOnePCAndThePreferredOneIsUsed() throws {
        let rig = try makeRig()
        let host = rig.rememberMoonlightPeer()

        XCTAssertTrue(rig.wol.hasDualProtocolPeer(for: rig.satellite.id))
        XCTAssertTrue(rig.wol.hasDualProtocolPeer(for: host.id))
        XCTAssertFalse(rig.wol.hasDualProtocolPeer(for: rig.plain.id))
        XCTAssertEqual(rig.wol.pcMacAddress(for: host.id), Self.mac)
        XCTAssertEqual(rig.wol.resolveEffectivePcId(for: rig.satellite.id), rig.satellite.id, "with no preference a PC is itself")

        rig.quickSettings.update(for: rig.satellite.id, inheriting: .defaults) { $0.preferredProtocol = .moonlight }
        XCTAssertEqual(rig.wol.resolveEffectivePcId(for: rig.satellite.id), host.id)

        rig.quickSettings.update(for: host.id, inheriting: .defaults) { $0.preferredProtocol = .satellite }
        XCTAssertEqual(rig.wol.resolveEffectivePcId(for: host.id), rig.satellite.id)

        rig.quickSettings.update(for: rig.plain.id, inheriting: .defaults) { $0.preferredProtocol = .moonlight }
        XCTAssertEqual(rig.wol.resolveEffectivePcId(for: rig.plain.id), rig.plain.id, "a PC that speaks one protocol is itself")
    }

    func testWakeAndPlayGoesToThePreferredProtocolsPC() async throws {
        let rig = try makeRig()
        let host = rig.rememberMoonlightPeer()
        rig.quickSettings.update(for: rig.satellite.id, inheriting: .defaults) { $0.preferredProtocol = .moonlight }
        var pressed: [String] = []
        rig.wol.onPressPlayAppTile = { _, pcId, _ in pressed.append(pcId) }

        rig.wol.wakeAndPlay(pcId: rig.satellite.id, appId: "42")
        await untilAwake(rig, host.id)

        XCTAssertEqual(pressed, [host.id])
        XCTAssertEqual(rig.sender.requests, [.init(mac: Self.mac, ip: "192.168.1.50")])
    }

    func testOnePCFoundOnBothProtocolsIsListedOnce() throws {
        let rig = try makeRig()
        var found = MoonlightHost(name: "Desk PC", address: "192.168.1.50", uniqueId: "ml-desk-1")
        found.macAddress = Self.mac
        rig.network.wifi.discoveredServers = [rig.satellite, rig.plain]
        rig.network.moonlight.discoveredHosts = [found]

        let hosts = rig.wol.deduplicatedDiscoveredHosts()

        XCTAssertEqual(hosts.count, 2, "the desk PC's two protocols are one row")
    }

    func testUnpairedOrRefusedSatelliteDoesNotOutrankPairedMoonlightHostInDeduplication() throws {
        let rig = try makeRig()
        let pairedHost = rig.rememberMoonlightPeer()
        rig.network.wifi.discoveredServers = [rig.satellite]
        rig.network.moonlight.discoveredHosts = [pairedHost]

        // Keyless remembered Satellite (backup-restored) must not outrank paired Moonlight host.
        let keylessDedup = rig.wol.deduplicatedDiscoveredHosts()
        XCTAssertEqual(keylessDedup.map(\.id), [pairedHost.id])
        XCTAssertEqual(keylessDedup.first?.activeProtocol, .moonlight)

        // Explicitly refused Satellite must also not outrank paired Moonlight host.
        rig.network.wifi.handleTerminalAuth(rig.satellite.id, loud: false)
        let refusedDedup = rig.wol.deduplicatedDiscoveredHosts()
        XCTAssertEqual(refusedDedup.map(\.id), [pairedHost.id])
        XCTAssertEqual(refusedDedup.first?.activeProtocol, .moonlight)
    }

    func testSleepIsNotAskedOfAMoonlightHostOrOfAPCThisDeviceHoldsNoKeyFor() throws {
        let rig = try makeRig()
        let host = rig.rememberMoonlightPeer()

        rig.wol.sleepPc(host.id)
        rig.wol.sleepPc(rig.plain.id)
        rig.wol.sleepPc("nobody")

        XCTAssertEqual(rig.sender.requests, [], "asking a PC to sleep wakes nothing")
    }
}
