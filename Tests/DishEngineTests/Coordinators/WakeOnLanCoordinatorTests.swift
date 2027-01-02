// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

/// Deterministic tests for `WakeOnLanCoordinator` (`D-101`, `D-116`, `X-14`):
/// 90 s cancellable wait, 15 s "Still waiting for the PC", cancel-then-rewake,
/// late answers after timeout without expired game launch, silent 1 Hz Satellite
/// polling (zero error notice spam), and non-mDNS manual-IP Moonlight wake probe.
@MainActor
final class WakeOnLanCoordinatorTests: XCTestCase {

    private static let mac = "AA:BB:CC:DD:EE:FF"

    @MainActor
    private struct Rig {
        let wol: WakeOnLanCoordinator
        let network: NetworkStack
        let quickSettings: StreamQuickSettingsStore
        let sender: FakeWakePacketSender
        let ticker: ManualTicker
        let clock: ManualNow
        let gateway: ScriptedMoonlightGateway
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

        func rememberMoonlightPeer(address: String = "192.168.1.50", uniqueId: String = "ml-desk-1") -> MoonlightHost {
            var host = MoonlightHost(name: "Desk PC", address: address, uniqueId: uniqueId, manual: true)
            host.macAddress = WakeOnLanCoordinatorTests.mac
            network.moonlight.rememberPaired(host, paired: true, answeredUniqueId: uniqueId)
            return host
        }

        func advance(seconds: TimeInterval) {
            clock.date = clock.date.addingTimeInterval(seconds)
            ticker.fire()
        }
    }

    private func makeRig() throws -> Rig {
        let defaults = try TestDefaults.fresh(self)
        let gateway = ScriptedMoonlightGateway()
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: gateway,
            identity: nil,
            edges: FakeMoonlightEdges(),
            discover: { [] }
        )
        let network = TestNetwork.stack(defaults: defaults, moonlight: moonlight)
        let quickSettings = StreamQuickSettingsStore(defaults: defaults)
        let sender = FakeWakePacketSender()
        let ticker = ManualTicker()
        let clock = ManualNow()
        let wol = WakeOnLanCoordinator(
            network: network,
            quickSettings: quickSettings,
            wakeSender: sender,
            ticker: ticker,
            now: clock.read
        )
        let rig = Rig(
            wol: wol,
            network: network,
            quickSettings: quickSettings,
            sender: sender,
            ticker: ticker,
            clock: clock,
            gateway: gateway
        )
        rig.remember(rig.satellite)
        rig.remember(rig.plain)
        return rig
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

    func testAWakeGoesToTheMACAndReachesOnceDiscovered() async throws {
        let rig = try makeRig()
        var reachedFor: [String] = []
        rig.wol.onConnect = { reachedFor.append($0) }

        rig.wol.wakePc(rig.satellite.id)
        XCTAssertEqual(rig.wol.wakePhase(for: rig.satellite.id), .waking(stillWaiting: false))
        XCTAssertTrue(rig.wol.pcPowerFacts(for: rig.satellite.id).isWaking)
        let sent = await waitUntil { !rig.sender.requests.isEmpty }
        XCTAssertTrue(sent)
        XCTAssertEqual(rig.sender.requests.first, .init(mac: Self.mac, ip: "192.168.1.50"))

        rig.network.wifi.discoveredServers = [rig.satellite]
        rig.wol.reconcileOnlineHosts()

        XCTAssertEqual(rig.wol.wakePhase(for: rig.satellite.id), .idle)
        XCTAssertFalse(rig.ticker.running)
        XCTAssertEqual(reachedFor, [rig.satellite.id])
    }

    func testFifteenSecondStillWaitingNinetySecondTimeoutAndLateAnswerPolicy() throws {
        let rig = try makeRig()
        var reachedFor: [String] = []
        var pressed: [String] = []
        rig.wol.onConnect = { reachedFor.append($0) }
        rig.wol.onPressPlayAppTile = { appId, _, _ in pressed.append(appId) }

        rig.wol.wakeAndPlay(pcId: rig.satellite.id, appId: "hades")
        XCTAssertEqual(rig.wol.wakePhase(for: rig.satellite.id), .waking(stillWaiting: false))

        rig.advance(seconds: 15)
        XCTAssertEqual(rig.wol.wakePhase(for: rig.satellite.id), .waking(stillWaiting: true))
        XCTAssertTrue(rig.wol.pcPowerFacts(for: rig.satellite.id).isStillWaiting)

        rig.advance(seconds: 75)
        XCTAssertEqual(rig.wol.wakePhase(for: rig.satellite.id), .timedOut)
        XCTAssertTrue(rig.wol.pcPowerFacts(for: rig.satellite.id).isTimedOut)
        XCTAssertFalse(rig.ticker.running)
        XCTAssertEqual(pressed, [])

        // Late answer at 95 s clears timedOut cleanly WITHOUT launching expired queued app.
        rig.network.wifi.discoveredServers = [rig.satellite]
        rig.wol.reconcileOnlineHosts()
        XCTAssertEqual(rig.wol.wakePhase(for: rig.satellite.id), .idle)
        XCTAssertEqual(reachedFor, [])
        XCTAssertEqual(pressed, [], "expired queued game must never auto-launch on late answer")
    }

    func testCancelImmediatelyClearsWakeAndDropsQueuedLaunch() throws {
        let rig = try makeRig()
        var pressed: [String] = []
        rig.wol.onPressPlayAppTile = { appId, _, _ in pressed.append(appId) }

        rig.wol.wakeAndPlay(pcId: rig.satellite.id, appId: "steam")
        XCTAssertTrue(rig.wol.wakePhase(for: rig.satellite.id).isWaking)
        XCTAssertTrue(rig.ticker.running)

        rig.wol.cancelWake(rig.satellite.id)
        XCTAssertEqual(rig.wol.wakePhase(for: rig.satellite.id), .idle)
        XCTAssertFalse(rig.ticker.running)

        rig.network.wifi.discoveredServers = [rig.satellite]
        rig.wol.reconcileOnlineHosts()
        XCTAssertEqual(pressed, [], "cancelled wake must not fire queued launch")

        rig.network.wifi.discoveredServers = []
        rig.wol.wakePc(rig.satellite.id)
        rig.wol.migratePcId(from: rig.satellite.id, to: "migrated-pc")
        XCTAssertEqual(rig.wol.wakePhase(for: rig.satellite.id), .idle)
        XCTAssertTrue(rig.wol.wakePhase(for: "migrated-pc").isWaking)
        rig.wol.forgetPc("migrated-pc")
        XCTAssertEqual(rig.wol.wakePhase(for: "migrated-pc"), .idle)
        XCTAssertFalse(rig.ticker.running)
    }

    func testWakeAndPlayPressesAtOnceWhereNoMACIsKnown() throws {
        let rig = try makeRig()
        var pressed: [String] = []
        rig.wol.onPressPlayAppTile = { appId, pcId, staysInView in pressed.append("\(appId) on \(pcId) \(staysInView)") }

        rig.wol.wakeAndPlay(pcId: rig.plain.id, appId: "steam")
        XCTAssertEqual(pressed, ["steam on \(rig.plain.id) false"], "a PC without learned MAC is tried immediately")
        XCTAssertEqual(rig.sender.requests, [])
    }

    func testManualIpNonMdnsMoonlightHostAnswersProbeSettlesReadyAndLaunchesQueuedApp() async throws {
        let rig = try makeRig()
        let host = rig.rememberMoonlightPeer(address: "10.0.0.77", uniqueId: "ml-manual-1")
        rig.quickSettings.update(for: rig.satellite.id, inheriting: .defaults) { $0.preferredProtocol = .moonlight }

        // While booting, /serverinfo is unreachable and mDNS discovers nothing.
        rig.gateway.answerPlain("/serverinfo", .unreachable)
        var pressed: [(String, String)] = []
        rig.wol.onPressPlayAppTile = { appId, pcId, _ in pressed.append((appId, pcId)) }

        rig.wol.wakeAndPlay(pcId: rig.satellite.id, appId: "42")
        XCTAssertEqual(rig.wol.wakePhase(for: host.id), .waking(stillWaiting: false))
        let probedWhileOff = await waitUntil { rig.gateway.count(.plain, "/serverinfo") >= 1 }
        XCTAssertTrue(probedWhileOff)
        XCTAssertEqual(rig.network.hub.summary(host.id)?.live, .saved)
        XCTAssertTrue(pressed.isEmpty)

        // Host finishes booting and answers /serverinfo without mDNS discovery.
        rig.gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        rig.advance(seconds: 1)
        let launched = await waitUntil { !pressed.isEmpty }
        XCTAssertTrue(launched, "manual-IP Moonlight host answering /serverinfo must settle online and fire queued launch")
        XCTAssertEqual(pressed.first?.0, "42")
        XCTAssertEqual(pressed.first?.1, host.id)
        XCTAssertEqual(rig.network.hub.summary(host.id)?.live, .ready, "non-mDNS probe answer marks Moonlight host ready")
        XCTAssertEqual(rig.wol.wakePhase(for: host.id), .idle)
    }

    func testSatelliteWakePollUsesSilentAutoReconnectWithZeroErrorNoticeSpam() async throws {
        let fixture = try SatelliteModelFixture(self)
        defer { fixture.tearDown() }
        var withMac = fixture.server
        withMac.macAddress = Self.mac
        fixture.satellite.pairingKeyHex = String(repeating: "2e", count: 32)
        fixture.keyStore.setPairingKeyHex(String(repeating: "2e", count: 32), for: withMac.id)
        fixture.network.wifi.store.remember(withMac)
        fixture.network.wifi.refreshRemembered()
        fixture.satellite.stop()

        fixture.container.connectionsStore.wakePc(withMac.id)
        let settledIdle = await fixture.waitUntil {
            fixture.network.wifi.get(withMac.id)?.state == .idle
        }
        XCTAssertTrue(settledIdle, "silent wake poll attempts reach and rests cleanly")
        XCTAssertNil(
            fixture.container.connectionsStore.connectionsFacts.paired.first(where: { $0.id == withMac.id })?.notice,
            "1 Hz Satellite wake polling must never spam Could not reach error notices while booting"
        )
        fixture.container.connectionsStore.cancelWake(withMac.id)
    }

    func testAPCThatSpeaksBothProtocolsIsOnePCAndThePreferredOneIsUsed() throws {
        let rig = try makeRig()
        let host = rig.rememberMoonlightPeer()

        XCTAssertTrue(rig.wol.hasDualProtocolPeer(for: rig.satellite.id))
        XCTAssertTrue(rig.wol.hasDualProtocolPeer(for: host.id))
        XCTAssertFalse(rig.wol.hasDualProtocolPeer(for: rig.plain.id))
        XCTAssertEqual(rig.wol.pcMacAddress(for: host.id), Self.mac)
        XCTAssertEqual(rig.wol.resolveEffectivePcId(for: rig.satellite.id), rig.satellite.id)

        rig.quickSettings.update(for: rig.satellite.id, inheriting: .defaults) { $0.preferredProtocol = .moonlight }
        XCTAssertEqual(rig.wol.resolveEffectivePcId(for: rig.satellite.id), host.id)

        rig.quickSettings.update(for: host.id, inheriting: .defaults) { $0.preferredProtocol = .satellite }
        XCTAssertEqual(rig.wol.resolveEffectivePcId(for: host.id), rig.satellite.id)

        rig.quickSettings.update(for: rig.plain.id, inheriting: .defaults) { $0.preferredProtocol = .moonlight }
        XCTAssertEqual(rig.wol.resolveEffectivePcId(for: rig.plain.id), rig.plain.id)
    }

    func testOnePCFoundOnBothProtocolsIsListedOnce() throws {
        let rig = try makeRig()
        var found = MoonlightHost(name: "Desk PC", address: "192.168.1.50", uniqueId: "ml-desk-1")
        found.macAddress = Self.mac
        rig.network.wifi.discoveredServers = [rig.satellite, rig.plain]
        rig.network.moonlight.discoveredHosts = [found]

        XCTAssertEqual(rig.wol.deduplicatedDiscoveredHosts().count, 2)
    }

    func testUnpairedOrRefusedSatelliteDoesNotOutrankPairedMoonlightHostInDeduplication() throws {
        let rig = try makeRig()
        let pairedHost = rig.rememberMoonlightPeer()
        rig.network.wifi.discoveredServers = [rig.satellite]
        rig.network.moonlight.discoveredHosts = [pairedHost]

        let keylessDedup = rig.wol.deduplicatedDiscoveredHosts()
        XCTAssertEqual(keylessDedup.map(\.id), [pairedHost.id])
        XCTAssertEqual(keylessDedup.first?.activeProtocol, .moonlight)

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

        XCTAssertEqual(rig.sender.requests, [])
    }

    func testCancelWakeAlsoCancelsInFlightSilentLinkingSatelliteAttempt() throws {
        let rig = try makeRig()
        let conn = rig.network.wifi.pooledConnection(for: rig.satellite)
        conn.markConnecting()
        XCTAssertEqual(conn.state, .linking)

        rig.wol.wakePc(rig.satellite.id)
        XCTAssertTrue(rig.wol.wakePhase(for: rig.satellite.id).isWaking)

        rig.wol.cancelWake(rig.satellite.id)
        XCTAssertEqual(rig.wol.wakePhase(for: rig.satellite.id), .idle)
        XCTAssertEqual(conn.state, .idle, "cancelling wake must also stop an in-flight silent Satellite connect")
    }

    func testManualIpMoonlightHostClearsProbeAnsweredWhenSubsequentProbeFails() async throws {
        let rig = try makeRig()
        let host = rig.rememberMoonlightPeer(address: "10.0.0.78", uniqueId: "ml-manual-2")
        rig.gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
        let answered = await rig.network.moonlight.probeWakeReachability(host.id)
        XCTAssertTrue(answered)
        XCTAssertTrue(rig.network.moonlight.probeAnsweredHostIds.contains(host.id))
        XCTAssertEqual(rig.network.hub.summary(host.id)?.live, .ready)

        // Host goes back to sleep: subsequent probe fails and clears probeAnsweredHostIds.
        rig.gateway.answerPlain("/serverinfo", .unreachable)
        _ = await rig.network.moonlight.probe(host)
        XCTAssertFalse(rig.network.moonlight.probeAnsweredHostIds.contains(host.id))
        XCTAssertEqual(rig.network.hub.summary(host.id)?.live, .saved, "sleeping manual-IP host must return offline so Wake PC reappears")
    }
}
