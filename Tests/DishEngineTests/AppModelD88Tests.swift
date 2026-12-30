// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Engine tests for D-88 additions: remembered offline controllers + Forget controller,
/// explicit `preselectedPcId` binding draft seeding, Edit address preserving TLS pins,
/// and `PcDetailPage` live telemetry ticking.
@MainActor
final class AppModelD88Tests: XCTestCase {

    private let dualSense = ControllerSlot(
        id: "pad-ds",
        name: "DualSense Wireless Controller",
        link: .bluetooth,
        capabilities: ControllerCapabilities(hasMotion: true, hasTouchpad: true, hasRumble: true, hasLightbar: true, hasBattery: true),
        battery: BatteryReading(level: 80, state: .discharging),
        family: .dualSense
    )

    private func makeContainer(pads: [ControllerSlot] = []) throws -> (AppContainer, FakeControllerSource, UserDefaults, ManualTicker) {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: pads)
        let diagTicker = ManualTicker()
        var seams = AppContainerSeams()
        seams.diagnostics = DiagnosticsSource(ticker: diagTicker)
        let container = AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: RecordedLocalNetworkAccess(),
            pads: ControllerStack(source: source, defaults: defaults),
            network: TestNetwork.stack(defaults: defaults),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults),
            seams: seams
        )
        return (container, source, defaults, diagTicker)
    }

    func testRememberedControllerPersistsOfflineWithStandingBindingAndForgetsCleanly() throws {
        let (container, source, _, _) = try makeContainer(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        container.network.wifi.store.remember(den)
        container.network.wifi.refreshRemembered()

        container.controllersStore.setControllerName("My Pad", for: "pad-ds")
        container.controllersStore.bind(slotId: "pad-ds", to: den.id)

        source.slots = []
        let offline = try XCTUnwrap(container.controllersStore.controllersFacts.controllers.first { $0.id == "pad-ds" })
        XCTAssertFalse(offline.connected)
        XCTAssertEqual(offline.name, "My Pad")
        XCTAssertNil(offline.batteryPercent)
        XCTAssertEqual(offline.destination?.id, den.id)

        container.controllersStore.forgetController(slotId: "pad-ds")
        XCTAssertNil(container.controllersStore.controllersFacts.controllers.first { $0.id == "pad-ds" })
        XCTAssertNil(container.network.hub.standingConnectionId(slotId: "pad-ds"))
        XCTAssertNil(container.pads.names.name(for: "pad-ds"))
    }

    func testPreselectedPcIdOverridesDefaultSeedAndRestoresD5Emulation() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        let office = DiscoveredServer(name: "Office PC", ip: "192.168.1.30", machineId: "office-1")
        container.network.wifi.store.remember(den)
        container.network.wifi.store.remember(office)
        container.network.wifi.refreshRemembered()
        container.pads.perPcEmulation.remember(.switchPro, slotId: "pad-ds", connectionId: office.id)

        let seed = container.controllersStore.unifiedBindingDraftSeed(slotId: "pad-ds", preselectedPcId: office.id)
        XCTAssertEqual(seed.destinationId, office.id)
        XCTAssertEqual(seed.emulateAs, .switchPro)
        XCTAssertTrue(seed.autoPreselected)
    }

    func testUpdateConnectionAddressMigratesSatelliteTLSPinAndPreservesKey() throws {
        let (container, _, _, _) = try makeContainer()
        let store = container.network.wifi.store
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", udpPort: 9876, httpPort: 9443, machineId: "den-1")
        store.remember(den)
        store.setSharedKey(String(repeating: "ab", count: 32), for: den.id)
        store.setCertPin(host: "192.168.1.24", fingerprintHex: "deadbeef")
        container.network.wifi.refreshRemembered()

        let portOnly = container.connectionsStore.updateConnectionAddress(id: den.id, address: "192.168.1.24:9555", udpPort: "9900")
        XCTAssertEqual(portOnly, den.id)
        XCTAssertEqual(store.certPin(host: "192.168.1.24"), "deadbeef", "port-only edit leaves TLS pin untouched")
        XCTAssertEqual(container.connectionsStore.connectionAddressInfo(id: den.id)?.address, "192.168.1.24:9555")
        XCTAssertEqual(container.connectionsStore.connectionAddressInfo(id: den.id)?.udpPort, "9900")

        let moved = container.connectionsStore.updateConnectionAddress(id: den.id, address: "192.168.1.99:9443", udpPort: "")
        XCTAssertEqual(moved, den.id)
        XCTAssertEqual(store.certPin(host: "192.168.1.99"), "deadbeef", "IP move migrates TLS pin cleanly")
        XCTAssertNil(store.certPin(host: "192.168.1.24"))
        XCTAssertEqual(store.sharedKey(for: den.id), String(repeating: "ab", count: 32))
        XCTAssertEqual(container.connectionsStore.connectionAddressInfo(id: den.id)?.address, "192.168.1.99")
    }

    func testPcDetailPageTicksDiagnosticsWhileVisible() throws {
        let (container, _, _, diagTicker) = try makeContainer(pads: [dualSense])
        XCTAssertFalse(diagTicker.running)
        container.connectionsStore.pageAppeared(.pcDetail)
        XCTAssertTrue(diagTicker.running)
        container.connectionsStore.pageDisappeared(.pcDetail)
        XCTAssertFalse(diagTicker.running)
    }

    func testLegacySatelliteEditAddressMigratesIdKeyBindingsEmulationNoticesAndPoolState() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let legacy = DiscoveredServer(name: "Old Box", ip: "192.168.1.24", udpPort: 9876, httpPort: 9443, machineId: "")
        let other = DiscoveredServer(name: "Other Box", ip: "192.168.1.50", udpPort: 9876, httpPort: 9443, machineId: "")
        let keyHex = String(repeating: "cd", count: 32)
        let seen = Date(timeIntervalSince1970: 1_800_000_000)
        seedLegacySatellite(container, legacy: legacy, other: other, keyHex: keyHex, seen: seen)

        XCTAssertNil(
            container.connectionsStore.updateConnectionAddress(id: legacy.id, address: "192.168.1.50:9443", udpPort: "9876"),
            "conflicting legacy target id must be rejected"
        )

        let nextId = try XCTUnwrap(
            container.connectionsStore.updateConnectionAddress(id: legacy.id, address: "192.168.1.88:9555", udpPort: "9900")
        )
        let store = container.network.wifi.store
        XCTAssertEqual(nextId, "wifi:192.168.1.88:9900")
        XCTAssertNil(store.sharedKey(for: legacy.id))
        XCTAssertEqual(store.sharedKey(for: nextId), keyHex)
        XCTAssertEqual(store.lastSeen(nextId), seen)
        XCTAssertNil(store.lastSeen(legacy.id))
        XCTAssertEqual(store.certPin(host: "192.168.1.88"), "pin-legacy")
        XCTAssertNil(store.certPin(host: "192.168.1.24"))
        XCTAssertEqual(container.network.hub.bindings["pad-ds"], nextId)
        XCTAssertEqual(container.network.hub.standingConnectionId(slotId: "pad-ds"), nextId)
        XCTAssertEqual(container.pads.perPcEmulation.remembered(slotId: "pad-ds", connectionId: nextId), .switchPro)
        XCTAssertNil(container.attemptNotices.state[nextId], "stale DHCP unreachable notice must not follow an IP edit")
        XCTAssertNil(container.attemptNotices.state[legacy.id])
        XCTAssertNil(container.network.wifi.connections[legacy.id])
        let migratedConn = try XCTUnwrap(container.network.wifi.connections[nextId])
        XCTAssertEqual(migratedConn.offeredProtocolVersion, 4)
        XCTAssertEqual(migratedConn.controllerIndex(of: "pad-ds"), 0)
        XCTAssertTrue(container.network.wifi.staleSatelliteIds.contains(nextId))
        XCTAssertFalse(container.network.wifi.staleSatelliteIds.contains(legacy.id))
        XCTAssertNotNil(container.network.wifi.motionStatus.statusFor(SlotKey(connectionId: nextId, slotId: "pad-ds")))
        XCTAssertTrue(container.network.wifi.discoveredServers.isEmpty)
    }

    private func seedLegacySatellite(
        _ container: AppContainer,
        legacy: DiscoveredServer,
        other: DiscoveredServer,
        keyHex: String,
        seen: Date
    ) {
        let store = container.network.wifi.store
        store.remember(legacy)
        store.remember(other)
        store.setSharedKey(keyHex, for: legacy.id)
        store.markSeen(legacy.id, at: seen)
        store.setCertPin(host: legacy.ip, fingerprintHex: "pin-legacy")
        container.network.wifi.refreshRemembered()
        container.network.wifi.discoveredServers = [legacy]
        container.network.wifi.markStale(legacy.id)
        container.network.wifi.motionStatus.setStatus(
            MotionBackendStatus(sinkSupportedForType: true, backendOk: true),
            for: SlotKey(connectionId: legacy.id, slotId: "pad-ds")
        )
        let pooled = container.network.wifi.pooledConnection(for: legacy)
        pooled.setOfferedProtocolVersion(4)
        container.controllersStore.bind(slotId: "pad-ds", to: legacy.id)
        container.pads.perPcEmulation.remember(.switchPro, slotId: "pad-ds", connectionId: legacy.id)
        container.recordNotice(.unreachable(detail: "timeout"), for: legacy.id)
    }

    func testSharedIpAndConflictingPinArePreservedOnSatelliteEditAndIpv6PrefillsBracketed() throws {
        let (container, _, _, _) = try makeContainer()
        let store = container.network.wifi.store
        let boxA = DiscoveredServer(name: "Box A", ip: "192.168.1.10", udpPort: 9876, httpPort: 9443, machineId: "mid-a")
        let boxB = DiscoveredServer(name: "Box B", ip: "192.168.1.10", udpPort: 9877, httpPort: 9444, machineId: "mid-b")
        let boxC = DiscoveredServer(name: "Box C", ip: "fe80::1", udpPort: 9876, httpPort: 9443, machineId: "mid-c")
        store.remember(boxA)
        store.remember(boxB)
        store.remember(boxC)
        store.setCertPin(host: "192.168.1.10", fingerprintHex: "pin-shared")
        store.setCertPin(host: "192.168.1.77", fingerprintHex: "pin-existing")
        container.network.wifi.refreshRemembered()

        container.network.wifi.discoveredServers = [
            DiscoveredServer(name: "Box C", ip: "192.168.1.200", udpPort: 9876, httpPort: 9443, machineId: "mid-c")
        ]
        XCTAssertEqual(container.connectionsStore.connectionAddressInfo(id: boxC.id)?.address, "[fe80::1]")

        XCTAssertEqual(container.connectionsStore.updateConnectionAddress(id: boxA.id, address: "192.168.1.20"), boxA.id)
        XCTAssertEqual(store.certPin(host: "192.168.1.10"), "pin-shared", "shared old IP pin stays while Box B still uses it")
        XCTAssertEqual(store.certPin(host: "192.168.1.20"), "pin-shared")

        XCTAssertEqual(container.connectionsStore.updateConnectionAddress(id: boxA.id, address: "192.168.1.77"), boxA.id)
        XCTAssertEqual(store.certPin(host: "192.168.1.77"), "pin-existing", "different existing pin at new IP is never overwritten")
        XCTAssertEqual(store.certPin(host: "192.168.1.20"), "pin-shared", "old IP pin stays when new IP held a conflicting pin")
    }

    func testMoonlightEditAddressMigratesPinResetsVerificationTearsDownPoolAndRejectsDuplicates() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let moonlight = container.network.moonlight
        let hostA = MoonlightHost(name: "Apollo", address: "192.168.1.40", httpPort: 47989)
        let hostB = MoonlightHost(name: "Other", address: "192.168.1.41", httpPort: 47989)
        moonlight.rememberPaired(hostA, paired: true, answeredUniqueId: "uid-a")
        moonlight.rememberPaired(hostB, paired: true, answeredUniqueId: "uid-b")
        moonlight.markVerified(hostA.id)
        moonlight.gateway.pinProven(hostId: hostA.id, certificateDER: Data([0x01, 0x02]))
        _ = moonlight.findOrCreate(hostA)
        container.controllersStore.bind(slotId: "pad-ds", to: hostA.id)
        container.pads.perPcEmulation.remember(.xboxWireless, slotId: "pad-ds", connectionId: hostA.id)
        container.recordNotice(.unreachable(detail: "offline"), for: hostA.id)

        XCTAssertNil(container.connectionsStore.updateConnectionAddress(id: hostA.id, address: "192.168.1.41"))

        let portEdited = try XCTUnwrap(container.connectionsStore.updateConnectionAddress(id: hostA.id, address: "192.168.1.40:48000"))
        XCTAssertEqual(portEdited, hostA.id)
        XCTAssertFalse(moonlight.verifiedHostIds.contains(hostA.id), "port edit requires fresh mTLS verification")
        XCTAssertEqual(moonlight.hostFor(hostA.id)?.httpPort, 48000)
        XCTAssertNil(container.attemptNotices.state[hostA.id], "port-only edit clears stale attempt notice")

        container.recordNotice(.unreachable(detail: "offline"), for: hostA.id)
        let movedId = try XCTUnwrap(container.connectionsStore.updateConnectionAddress(id: hostA.id, address: "192.168.1.99:47989"))
        XCTAssertEqual(movedId, MoonlightHostStore.hostId(address: "192.168.1.99"))
        XCTAssertFalse(moonlight.verifiedHostIds.contains(movedId), "address move requires fresh mTLS verification")
        XCTAssertEqual(container.network.hub.bindings["pad-ds"], movedId)
        XCTAssertEqual(container.pads.perPcEmulation.remembered(slotId: "pad-ds", connectionId: movedId), .xboxWireless)
        XCTAssertNil(container.attemptNotices.state[movedId], "stale host unreachable notice must not follow an IP edit")
        XCTAssertNil(container.attemptNotices.state[hostA.id])
        let scripted = try XCTUnwrap(moonlight.gateway as? ScriptedMoonlightGateway)
        XCTAssertEqual(scripted.provenPins[movedId], Data([0x01, 0x02]))
        XCTAssertNil(scripted.provenPins[hostA.id])

        let gateway = MoonlightGateway(identity: nil, pins: container.network.wifi.store.pins)
        gateway.pinProven(hostId: "ml:from", certificateDER: Data([0x01, 0x02]))
        XCTAssertTrue(gateway.migratePin(from: "ml:from", to: "ml:to"))
        XCTAssertEqual(gateway.pinnedFingerprint(hostId: "ml:to"), sha256FingerprintHex(Data([0x01, 0x02])))
        XCTAssertNil(gateway.pinnedFingerprint(hostId: "ml:from"))
        gateway.pinProven(hostId: "ml:conflict", certificateDER: Data([0xAA]))
        XCTAssertFalse(gateway.migratePin(from: "ml:to", to: "ml:conflict"))
        XCTAssertEqual(gateway.pinnedFingerprint(hostId: "ml:conflict"), sha256FingerprintHex(Data([0xAA])))
    }

    func testOfflineApplyBindingDraftDoesNotMutatePreferencesAndIdleSatelliteLeavesStreamingFalse() throws {
        let (container, source, _, _) = try makeContainer(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        container.network.wifi.store.remember(den)
        container.network.wifi.refreshRemembered()
        container.controllersStore.setControllerName("My Pad", for: "pad-ds")
        container.pads.types.setType(.dualSense, for: "pad-ds")
        container.pads.perPcEmulation.remember(.dualSense, slotId: "pad-ds", connectionId: den.id)

        source.slots = []
        container.controllersStore.applyBindingDraft(slotId: "pad-ds", connectionId: den.id, emulateAs: .xboxWireless)
        XCTAssertEqual(container.controllersStore.controllersFacts.apply?.progress, .failed(.padGone))
        XCTAssertEqual(container.pads.types.typeFor("pad-ds"), .dualSense, "offline apply must not mutate picked type")
        XCTAssertEqual(
            container.pads.perPcEmulation.remembered(slotId: "pad-ds", connectionId: den.id),
            .dualSense,
            "offline apply must not mutate per-PC emulation memory"
        )

        XCTAssertFalse(container.hasActiveStreamingSession, "idle remembered PC has no active streaming session")
    }

    func testActiveSatelliteCollisionDoesNotTearDownAndIpMoveReconnectsCleanly() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let store = container.network.wifi.store
        let legacy = DiscoveredServer(name: "Box 1", ip: "192.0.2.10", udpPort: 9876, httpPort: 9443, machineId: "")
        let other = DiscoveredServer(name: "Box 2", ip: "192.0.2.20", udpPort: 9876, httpPort: 9443, machineId: "")
        store.remember(legacy)
        store.remember(other)
        store.setSharedKey(String(repeating: "ef", count: 32), for: legacy.id)
        store.setCertPin(host: "192.0.2.10", fingerprintHex: "pin-box1")
        container.network.wifi.refreshRemembered()

        let conn = container.network.wifi.pooledConnection(for: legacy)
        conn.markConnecting()
        XCTAssertTrue(conn.hasSession)

        XCTAssertNil(container.connectionsStore.updateConnectionAddress(id: legacy.id, address: "192.0.2.20:9443", udpPort: "9876"))
        XCTAssertTrue(conn.hasSession, "rejected collision must not tear down the active session")

        let nextId = try XCTUnwrap(
            container.connectionsStore.updateConnectionAddress(id: legacy.id, address: "192.0.2.30:9443", udpPort: "9876")
        )
        XCTAssertEqual(nextId, "wifi:192.0.2.30:9876")
        XCTAssertEqual(conn.state, .idle, "old connection torn down before migration")
        XCTAssertNil(store.certPin(host: "192.0.2.10"))
        XCTAssertEqual(store.certPin(host: "192.0.2.30"), "pin-box1")
        XCTAssertEqual(container.network.wifi.connections[nextId]?.state, .linking, "migrated connection reconnects")
        container.network.wifi.disconnect(id: nextId)
    }
}

extension AppModelD88Tests {
    func testUnbindingAfterSetupClearsItsCompletedApply() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let host = MoonlightHost(name: "Den", address: "192.0.2.1")
        container.network.moonlight.rememberPaired(host, paired: true)
        container.controllersStore.bind(slotId: dualSense.id, to: host.id)
        XCTAssertEqual(container.controllersStore.controllersFacts.apply?.progress, .done)
        container.controllersStore.unbind(slotId: onScreenSlotId)
        XCTAssertEqual(container.controllersStore.controllersFacts.apply?.progress, .done)

        container.controllersStore.unbind(slotId: dualSense.id)
        XCTAssertNil(container.controllersStore.controllersFacts.apply)
        XCTAssertNil(container.network.hub.standingConnectionId(slotId: dualSense.id))
    }

    func testUnbindingDuringAnApplyEndsItsWatch() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let pc = DiscoveredServer(name: "Den", ip: "192.0.2.1", machineId: "den")
        container.network.wifi.pooledConnection(for: pc).markConnecting()
        container.controllersStore.bind(slotId: dualSense.id, to: pc.id)
        XCTAssertTrue(container.isWatchingApply)

        container.controllersStore.unbind(slotId: dualSense.id)
        container.slotConfirmed(connectionId: pc.id, slotId: dualSense.id)
        XCTAssertFalse(container.isWatchingApply)
        XCTAssertFalse(container.hasApplyRollback)
        XCTAssertNil(container.controllersStore.controllersFacts.apply)
    }

    func testForgettingASatelliteClearsItsFailedApply() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let pc = DiscoveredServer(name: "Den", ip: "192.0.2.1", machineId: "den")
        container.network.wifi.pooledConnection(for: pc).markConnecting()
        container.controllersStore.bind(slotId: dualSense.id, to: pc.id)
        container.slotRefused(dualSense.id)
        XCTAssertEqual(container.controllersStore.controllersFacts.apply?.progress, .failed(.rejected))

        container.connectionsStore.forget(pc.id)
        XCTAssertNil(container.controllersStore.controllersFacts.apply)
    }

    func testForgettingAMoonlightHostClearsOnlyItsApply() throws {
        let (container, _, _, _) = try makeContainer(pads: [dualSense])
        let host = MoonlightHost(name: "Den", address: "192.0.2.1")
        container.network.moonlight.rememberPaired(host, paired: true)
        container.controllersStore.bind(slotId: dualSense.id, to: host.id)
        container.connectionsStore.forget("other")
        XCTAssertEqual(container.controllersStore.controllersFacts.apply?.progress, .done)

        container.forgetMoonlightHost(host.id)
        XCTAssertNil(container.controllersStore.controllersFacts.apply)
    }
}
