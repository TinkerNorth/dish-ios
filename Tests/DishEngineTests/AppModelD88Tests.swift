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

    private func makeModel(pads: [ControllerSlot] = []) throws -> (AppModel, FakeControllerSource, UserDefaults, ManualTicker) {
        let defaults = try TestDefaults.fresh(self)
        let source = FakeControllerSource(slots: pads)
        let diagTicker = ManualTicker()
        let model = AppModel(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: RecordedLocalNetworkAccess(),
            pads: ControllerStack(source: source, defaults: defaults),
            network: TestNetwork.stack(defaults: defaults),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            diagnostics: DiagnosticsSource(ticker: diagTicker),
            controllerDb: .offline(defaults: defaults)
        )
        return (model, source, defaults, diagTicker)
    }

    func testRememberedControllerPersistsOfflineWithStandingBindingAndForgetsCleanly() throws {
        let (model, source, _, _) = try makeModel(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        model.network.wifi.store.remember(den)
        model.network.wifi.refreshRemembered()

        model.setControllerName("My Pad", for: "pad-ds")
        model.bind(slotId: "pad-ds", to: den.id)

        source.slots = []
        let offline = try XCTUnwrap(model.controllersFacts.controllers.first { $0.id == "pad-ds" })
        XCTAssertFalse(offline.connected)
        XCTAssertEqual(offline.name, "My Pad")
        XCTAssertNil(offline.batteryPercent)
        XCTAssertEqual(offline.destination?.id, den.id)

        model.forgetController(slotId: "pad-ds")
        XCTAssertNil(model.controllersFacts.controllers.first { $0.id == "pad-ds" })
        XCTAssertNil(model.network.hub.standingConnectionId(slotId: "pad-ds"))
        XCTAssertNil(model.pads.names.name(for: "pad-ds"))
    }

    func testPreselectedPcIdOverridesDefaultSeedAndRestoresD5Emulation() throws {
        let (model, _, _, _) = try makeModel(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        let office = DiscoveredServer(name: "Office PC", ip: "192.168.1.30", machineId: "office-1")
        model.network.wifi.store.remember(den)
        model.network.wifi.store.remember(office)
        model.network.wifi.refreshRemembered()
        model.pads.perPcEmulation.remember(.switchPro, slotId: "pad-ds", connectionId: office.id)

        let seed = model.unifiedBindingDraftSeed(slotId: "pad-ds", preselectedPcId: office.id)
        XCTAssertEqual(seed.destinationId, office.id)
        XCTAssertEqual(seed.emulateAs, .switchPro)
        XCTAssertTrue(seed.autoPreselected)
    }

    func testUpdateConnectionAddressMigratesSatelliteTLSPinAndPreservesKey() throws {
        let (model, _, _, _) = try makeModel()
        let store = model.network.wifi.store
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", udpPort: 9876, httpPort: 9443, machineId: "den-1")
        store.remember(den)
        store.setSharedKey(String(repeating: "ab", count: 32), for: den.id)
        store.setCertPin(host: "192.168.1.24", fingerprintHex: "deadbeef")
        model.network.wifi.refreshRemembered()

        let portOnly = model.updateConnectionAddress(id: den.id, address: "192.168.1.24:9555", udpPort: "9900")
        XCTAssertEqual(portOnly, den.id)
        XCTAssertEqual(store.certPin(host: "192.168.1.24"), "deadbeef", "port-only edit leaves TLS pin untouched")
        XCTAssertEqual(model.connectionAddressInfo(id: den.id)?.address, "192.168.1.24:9555")
        XCTAssertEqual(model.connectionAddressInfo(id: den.id)?.udpPort, "9900")

        let moved = model.updateConnectionAddress(id: den.id, address: "192.168.1.99:9443", udpPort: "")
        XCTAssertEqual(moved, den.id)
        XCTAssertEqual(store.certPin(host: "192.168.1.99"), "deadbeef", "IP move migrates TLS pin cleanly")
        XCTAssertNil(store.certPin(host: "192.168.1.24"))
        XCTAssertEqual(store.sharedKey(for: den.id), String(repeating: "ab", count: 32))
        XCTAssertEqual(model.connectionAddressInfo(id: den.id)?.address, "192.168.1.99")
    }

    func testPcDetailPageTicksDiagnosticsWhileVisible() throws {
        let (model, _, _, diagTicker) = try makeModel(pads: [dualSense])
        XCTAssertFalse(diagTicker.running)
        model.pageAppeared(.pcDetail)
        XCTAssertTrue(diagTicker.running)
        model.pageDisappeared(.pcDetail)
        XCTAssertFalse(diagTicker.running)
    }

    func testLegacySatelliteEditAddressMigratesIdKeyBindingsEmulationNoticesAndPoolState() throws {
        let (model, _, _, _) = try makeModel(pads: [dualSense])
        let legacy = DiscoveredServer(name: "Old Box", ip: "192.168.1.24", udpPort: 9876, httpPort: 9443, machineId: "")
        let other = DiscoveredServer(name: "Other Box", ip: "192.168.1.50", udpPort: 9876, httpPort: 9443, machineId: "")
        let keyHex = String(repeating: "cd", count: 32)
        let seen = Date(timeIntervalSince1970: 1_800_000_000)
        seedLegacySatellite(model, legacy: legacy, other: other, keyHex: keyHex, seen: seen)

        XCTAssertNil(
            model.updateConnectionAddress(id: legacy.id, address: "192.168.1.50:9443", udpPort: "9876"),
            "conflicting legacy target id must be rejected"
        )

        let nextId = try XCTUnwrap(model.updateConnectionAddress(id: legacy.id, address: "192.168.1.88:9555", udpPort: "9900"))
        let store = model.network.wifi.store
        XCTAssertEqual(nextId, "wifi:192.168.1.88:9900")
        XCTAssertNil(store.sharedKey(for: legacy.id))
        XCTAssertEqual(store.sharedKey(for: nextId), keyHex)
        XCTAssertEqual(store.lastSeen(nextId), seen)
        XCTAssertNil(store.lastSeen(legacy.id))
        XCTAssertEqual(store.certPin(host: "192.168.1.88"), "pin-legacy")
        XCTAssertNil(store.certPin(host: "192.168.1.24"))
        XCTAssertEqual(model.network.hub.bindings["pad-ds"], nextId)
        XCTAssertEqual(model.network.hub.standingConnectionId(slotId: "pad-ds"), nextId)
        XCTAssertEqual(model.pads.perPcEmulation.remembered(slotId: "pad-ds", connectionId: nextId), .switchPro)
        XCTAssertNil(model.attemptNotices.state[nextId], "stale DHCP unreachable notice must not follow an IP edit")
        XCTAssertNil(model.attemptNotices.state[legacy.id])
        XCTAssertNil(model.network.wifi.connections[legacy.id])
        let migratedConn = try XCTUnwrap(model.network.wifi.connections[nextId])
        XCTAssertEqual(migratedConn.offeredProtocolVersion, 4)
        XCTAssertEqual(migratedConn.controllerIndex(of: "pad-ds"), 0)
        XCTAssertTrue(model.network.wifi.staleSatelliteIds.contains(nextId))
        XCTAssertFalse(model.network.wifi.staleSatelliteIds.contains(legacy.id))
        XCTAssertNotNil(model.network.wifi.motionStatus.statusFor(SlotKey(connectionId: nextId, slotId: "pad-ds")))
        XCTAssertTrue(model.network.wifi.discoveredServers.isEmpty)
    }

    private func seedLegacySatellite(
        _ model: AppModel,
        legacy: DiscoveredServer,
        other: DiscoveredServer,
        keyHex: String,
        seen: Date
    ) {
        let store = model.network.wifi.store
        store.remember(legacy)
        store.remember(other)
        store.setSharedKey(keyHex, for: legacy.id)
        store.markSeen(legacy.id, at: seen)
        store.setCertPin(host: legacy.ip, fingerprintHex: "pin-legacy")
        model.network.wifi.refreshRemembered()
        model.network.wifi.discoveredServers = [legacy]
        model.network.wifi.markStale(legacy.id)
        model.network.wifi.motionStatus.setStatus(
            MotionBackendStatus(sinkSupportedForType: true, backendOk: true),
            for: SlotKey(connectionId: legacy.id, slotId: "pad-ds")
        )
        let pooled = model.network.wifi.pooledConnection(for: legacy)
        pooled.setOfferedProtocolVersion(4)
        model.bind(slotId: "pad-ds", to: legacy.id)
        model.pads.perPcEmulation.remember(.switchPro, slotId: "pad-ds", connectionId: legacy.id)
        model.recordNotice(.unreachable(detail: "timeout"), for: legacy.id)
    }

    func testSharedIpAndConflictingPinArePreservedOnSatelliteEditAndIpv6PrefillsBracketed() throws {
        let (model, _, _, _) = try makeModel()
        let store = model.network.wifi.store
        let boxA = DiscoveredServer(name: "Box A", ip: "192.168.1.10", udpPort: 9876, httpPort: 9443, machineId: "mid-a")
        let boxB = DiscoveredServer(name: "Box B", ip: "192.168.1.10", udpPort: 9877, httpPort: 9444, machineId: "mid-b")
        let boxC = DiscoveredServer(name: "Box C", ip: "fe80::1", udpPort: 9876, httpPort: 9443, machineId: "mid-c")
        store.remember(boxA)
        store.remember(boxB)
        store.remember(boxC)
        store.setCertPin(host: "192.168.1.10", fingerprintHex: "pin-shared")
        store.setCertPin(host: "192.168.1.77", fingerprintHex: "pin-existing")
        model.network.wifi.refreshRemembered()

        // Stale Bonjour cache with different IP must not shadow rememberedServer in connectionAddressInfo.
        model.network.wifi.discoveredServers = [
            DiscoveredServer(name: "Box C", ip: "192.168.1.200", udpPort: 9876, httpPort: 9443, machineId: "mid-c")
        ]
        XCTAssertEqual(model.connectionAddressInfo(id: boxC.id)?.address, "[fe80::1]")

        XCTAssertEqual(model.updateConnectionAddress(id: boxA.id, address: "192.168.1.20"), boxA.id)
        XCTAssertEqual(store.certPin(host: "192.168.1.10"), "pin-shared", "shared old IP pin stays while Box B still uses it")
        XCTAssertEqual(store.certPin(host: "192.168.1.20"), "pin-shared")

        XCTAssertEqual(model.updateConnectionAddress(id: boxA.id, address: "192.168.1.77"), boxA.id)
        XCTAssertEqual(store.certPin(host: "192.168.1.77"), "pin-existing", "different existing pin at new IP is never overwritten")
        XCTAssertEqual(store.certPin(host: "192.168.1.20"), "pin-shared", "old IP pin stays when new IP held a conflicting pin")
    }

    func testMoonlightEditAddressMigratesPinResetsVerificationTearsDownPoolAndRejectsDuplicates() throws {
        let (model, _, _, _) = try makeModel(pads: [dualSense])
        let moonlight = model.network.moonlight
        let hostA = MoonlightHost(name: "Apollo", address: "192.168.1.40", httpPort: 47989)
        let hostB = MoonlightHost(name: "Other", address: "192.168.1.41", httpPort: 47989)
        moonlight.rememberPaired(hostA, paired: true, answeredUniqueId: "uid-a")
        moonlight.rememberPaired(hostB, paired: true, answeredUniqueId: "uid-b")
        moonlight.markVerified(hostA.id)
        moonlight.gateway.pinProven(hostId: hostA.id, certificateDER: Data([0x01, 0x02]))
        _ = moonlight.findOrCreate(hostA)
        model.bind(slotId: "pad-ds", to: hostA.id)
        model.pads.perPcEmulation.remember(.xboxWireless, slotId: "pad-ds", connectionId: hostA.id)
        model.recordNotice(.unreachable(detail: "offline"), for: hostA.id)

        XCTAssertNil(model.updateConnectionAddress(id: hostA.id, address: "192.168.1.41"))

        let portEdited = try XCTUnwrap(model.updateConnectionAddress(id: hostA.id, address: "192.168.1.40:48000"))
        XCTAssertEqual(portEdited, hostA.id)
        XCTAssertFalse(moonlight.verifiedHostIds.contains(hostA.id), "port edit requires fresh mTLS verification")
        XCTAssertEqual(moonlight.hostFor(hostA.id)?.httpPort, 48000)
        XCTAssertNil(model.attemptNotices.state[hostA.id], "port-only edit clears stale attempt notice")

        model.recordNotice(.unreachable(detail: "offline"), for: hostA.id)
        let movedId = try XCTUnwrap(model.updateConnectionAddress(id: hostA.id, address: "192.168.1.99:47989"))
        XCTAssertEqual(movedId, MoonlightHostStore.hostId(address: "192.168.1.99"))
        XCTAssertFalse(moonlight.verifiedHostIds.contains(movedId), "address move requires fresh mTLS verification")
        XCTAssertEqual(model.network.hub.bindings["pad-ds"], movedId)
        XCTAssertEqual(model.pads.perPcEmulation.remembered(slotId: "pad-ds", connectionId: movedId), .xboxWireless)
        XCTAssertNil(model.attemptNotices.state[movedId], "stale host unreachable notice must not follow an IP edit")
        XCTAssertNil(model.attemptNotices.state[hostA.id])
        let scripted = try XCTUnwrap(moonlight.gateway as? ScriptedMoonlightGateway)
        XCTAssertEqual(scripted.provenPins[movedId], Data([0x01, 0x02]))
        XCTAssertNil(scripted.provenPins[hostA.id])

        let gateway = MoonlightGateway(identity: nil, pins: model.network.wifi.store.pins)
        gateway.pinProven(hostId: "ml:from", certificateDER: Data([0x01, 0x02]))
        XCTAssertTrue(gateway.migratePin(from: "ml:from", to: "ml:to"))
        XCTAssertEqual(gateway.pinnedFingerprint(hostId: "ml:to"), sha256FingerprintHex(Data([0x01, 0x02])))
        XCTAssertNil(gateway.pinnedFingerprint(hostId: "ml:from"))
        gateway.pinProven(hostId: "ml:conflict", certificateDER: Data([0xAA]))
        XCTAssertFalse(gateway.migratePin(from: "ml:to", to: "ml:conflict"))
        XCTAssertEqual(gateway.pinnedFingerprint(hostId: "ml:conflict"), sha256FingerprintHex(Data([0xAA])))
    }

    func testOfflineApplyBindingDraftDoesNotMutatePreferencesAndIdleSatelliteLeavesStreamingFalse() throws {
        let (model, source, _, _) = try makeModel(pads: [dualSense])
        let den = DiscoveredServer(name: "Den PC", ip: "192.168.1.24", machineId: "den-1")
        model.network.wifi.store.remember(den)
        model.network.wifi.refreshRemembered()
        model.setControllerName("My Pad", for: "pad-ds")
        model.pads.types.setType(.dualSense, for: "pad-ds")
        model.pads.perPcEmulation.remember(.dualSense, slotId: "pad-ds", connectionId: den.id)

        source.slots = []
        model.applyBindingDraft(slotId: "pad-ds", connectionId: den.id, emulateAs: .xboxWireless)
        XCTAssertEqual(model.controllersFacts.apply?.progress, .failed(.padGone))
        XCTAssertEqual(model.pads.types.typeFor("pad-ds"), .dualSense, "offline apply must not mutate picked type")
        XCTAssertEqual(
            model.pads.perPcEmulation.remembered(slotId: "pad-ds", connectionId: den.id),
            .dualSense,
            "offline apply must not mutate per-PC emulation memory"
        )

        XCTAssertFalse(model.hasActiveStreamingSession, "idle remembered PC has no active streaming session")
    }

    func testActiveSatelliteCollisionDoesNotTearDownAndIpMoveReconnectsCleanly() throws {
        let (model, _, _, _) = try makeModel(pads: [dualSense])
        let store = model.network.wifi.store
        let legacy = DiscoveredServer(name: "Box 1", ip: "192.0.2.10", udpPort: 9876, httpPort: 9443, machineId: "")
        let other = DiscoveredServer(name: "Box 2", ip: "192.0.2.20", udpPort: 9876, httpPort: 9443, machineId: "")
        store.remember(legacy)
        store.remember(other)
        store.setSharedKey(String(repeating: "ef", count: 32), for: legacy.id)
        store.setCertPin(host: "192.0.2.10", fingerprintHex: "pin-box1")
        model.network.wifi.refreshRemembered()

        let conn = model.network.wifi.pooledConnection(for: legacy)
        conn.markConnecting()
        XCTAssertTrue(conn.hasSession)

        XCTAssertNil(model.updateConnectionAddress(id: legacy.id, address: "192.0.2.20:9443", udpPort: "9876"))
        XCTAssertTrue(conn.hasSession, "rejected collision must not tear down the active session")

        let nextId = try XCTUnwrap(model.updateConnectionAddress(id: legacy.id, address: "192.0.2.30:9443", udpPort: "9876"))
        XCTAssertEqual(nextId, "wifi:192.0.2.30:9876")
        XCTAssertEqual(conn.state, .idle, "old connection torn down before migration")
        XCTAssertNil(store.certPin(host: "192.0.2.10"))
        XCTAssertEqual(store.certPin(host: "192.0.2.30"), "pin-box1")
        XCTAssertEqual(model.network.wifi.connections[nextId]?.state, .linking, "migrated connection reconnects")
        model.network.wifi.disconnect(id: nextId)
    }
}

extension AppModelD88Tests {
    func testUnbindingAfterSetupClearsItsCompletedApply() throws {
        let (model, _, _, _) = try makeModel(pads: [dualSense])
        let host = MoonlightHost(name: "Den", address: "192.0.2.1")
        model.network.moonlight.rememberPaired(host, paired: true)
        model.bind(slotId: dualSense.id, to: host.id)
        XCTAssertEqual(model.controllersFacts.apply?.progress, .done)
        model.unbind(slotId: onScreenSlotId)
        XCTAssertEqual(model.controllersFacts.apply?.progress, .done)

        model.unbind(slotId: dualSense.id)
        XCTAssertNil(model.controllersFacts.apply)
        XCTAssertNil(model.network.hub.standingConnectionId(slotId: dualSense.id))
    }

    func testUnbindingDuringAnApplyEndsItsWatch() throws {
        let (model, _, _, _) = try makeModel(pads: [dualSense])
        let pc = DiscoveredServer(name: "Den", ip: "192.0.2.1", machineId: "den")
        model.network.wifi.pooledConnection(for: pc).markConnecting()
        model.bind(slotId: dualSense.id, to: pc.id)
        XCTAssertNotNil(model.applyWatch)

        model.unbind(slotId: dualSense.id)
        model.slotConfirmed(connectionId: pc.id, slotId: dualSense.id)
        XCTAssertNil(model.applyWatch)
        XCTAssertNil(model.applyRollback)
        XCTAssertNil(model.controllersFacts.apply)
    }

    func testForgettingASatelliteClearsItsFailedApply() throws {
        let (model, _, _, _) = try makeModel(pads: [dualSense])
        let pc = DiscoveredServer(name: "Den", ip: "192.0.2.1", machineId: "den")
        model.network.wifi.pooledConnection(for: pc).markConnecting()
        model.bind(slotId: dualSense.id, to: pc.id)
        model.slotRefused(dualSense.id)
        XCTAssertEqual(model.controllersFacts.apply?.progress, .failed(.rejected))

        model.forget(pc.id)
        XCTAssertNil(model.controllersFacts.apply)
    }

    func testForgettingAMoonlightHostClearsOnlyItsApply() throws {
        let (model, _, _, _) = try makeModel(pads: [dualSense])
        let host = MoonlightHost(name: "Den", address: "192.0.2.1")
        model.network.moonlight.rememberPaired(host, paired: true)
        model.bind(slotId: dualSense.id, to: host.id)
        model.forget("other")
        XCTAssertEqual(model.controllersFacts.apply?.progress, .done)

        model.forgetMoonlightHost(host.id)
        XCTAssertNil(model.controllersFacts.apply)
    }
}
