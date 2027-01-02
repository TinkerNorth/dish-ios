// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import os
import XCTest
@testable import DishCore
@testable import DishEngine

final class Dish1EngineTests: XCTestCase {

    /// Reproduces M-7 multi-PC wake-lock bug:
    /// PC A is streaming with 2 bound controllers that are currently away (`active == 0`),
    /// while PC B is streaming with 1 active controller (`active == 1`).
    /// Picking a single session (PC A) previously returned `false` and let iOS lock the screen;
    /// the union across ALL live sessions must return `true`.
    func testMultiPcWakeLockComputesUnionAcrossAllLiveSessions() {
        let pcA = SessionFact(id: "pc-a", pcName: "Office PC", pads: 2, active: 0, latencyMs: 4, phase: .streaming)
        let pcB = SessionFact(id: "pc-b", pcName: "Living Room PC", pads: 1, active: 1, latencyMs: 5, phase: .streaming)

        XCTAssertFalse(screenHeld(session: pcA, keepScreenOn: true), "single-PC check on PC A alone misses PC B")
        XCTAssertTrue(screenHeld(sessions: [pcA, pcB], keepScreenOn: true), "union across PC A and PC B must hold screen awake")
        XCTAssertFalse(screenHeld(sessions: [pcA, pcB], keepScreenOn: false), "setting off releases wake lock")

        let pcBStopped = SessionFact(id: "pc-b", pcName: "Living Room PC", pads: 1, active: 1, latencyMs: nil, phase: .stoppedResponding)
        XCTAssertFalse(screenHeld(sessions: [pcA, pcBStopped], keepScreenOn: true))
    }

    func testSatelliteSlotTableAllocatesDynamicSixteenSlots() {
        var table = SatelliteSlotTable(maxControllers: 16)
        var assigned: [Int] = []
        for idx in 0 ..< 16 {
            let slotIndex = table.attach(
                "pad-\(idx)",
                controllerType: Int(ProtocolConstants.controllerTypeXbox),
                capabilities: ControllerCapabilities(),
                emulateAs: .xboxWireless
            )
            XCTAssertNotNil(slotIndex)
            assigned.append(slotIndex ?? -1)
        }
        XCTAssertEqual(assigned, Array(0 ..< 16))
        XCTAssertNil(table.attach(
            "pad-16",
            controllerType: Int(ProtocolConstants.controllerTypeXbox),
            capabilities: ControllerCapabilities(),
            emulateAs: .xboxWireless
        ))
    }

    func testSatelliteClientProtocolV5SessionPointerSends18BytePayloadWhenGranted() throws {
        let captured = OSAllocatedUnfairLock(initialState: [Data]())
        let client = SatelliteClient(sendDatagram: { _, bytes, count, _, _, _ in
            if let bytes, count > 0 {
                let packet = Data(bytes: bytes, count: count)
                captured.withLock { $0.append(packet) }
            }
            return count
        })
        let key = SymmetricKey(data: Data(repeating: 0xAB, count: 32))
        let token: UInt32 = 0x0102_0304
        XCTAssertTrue(client.setConnectionParams(host: "127.0.0.1", udpPort: 9876, token: token, sessionKey: key, protocolVersion: 5))
        let sample = TouchpadSample(
            finger0: TouchpadFinger(active: true, id: 1, x: 500, y: 300),
            finger1: .none,
            buttonPressed: true,
            rightPressed: false,
            scrollV: 0
        )

        client.sendPointer(sample: sample, eventTimeMs: 100)
        client.flushSends()
        XCTAssertEqual(captured.withLock(\.count), 0, "gated on mouseControlGranted")

        client.mouseControlGranted.store(true, ordering: .releasing)
        client.sendPointer(sample: sample, eventTimeMs: 100)
        client.flushSends()
        XCTAssertEqual(captured.withLock(\.count), 1)

        let packet = try XCTUnwrap(captured.withLock(\.first))
        let parsed = try XCTUnwrap(PacketCodec.parse(packet))
        XCTAssertEqual(parsed.header.token, token)
        let plain = try SessionCrypto.open(
            parsed.box,
            key: key,
            direction: .up,
            counter: parsed.header.counter,
            token: token
        )
        let inner = try XCTUnwrap(PacketCodec.parseInner(plain))
        XCTAssertEqual(inner.msgType, ProtocolConstants.msgPointer)
        XCTAssertEqual(inner.payload.count, 18)
        XCTAssertEqual(inner.payload, Encoders.sessionPointerPayload(sample: sample, eventTimeMs: 100))
    }

    func testSatelliteClientHandlesUipiPointerRefusedAndCleared() throws {
        let client = SatelliteClient(sendDatagram: { _, _, count, _, _, _ in count })
        let key = SymmetricKey(data: Data(repeating: 0xAB, count: 32))
        let token: UInt32 = 0x0102_0304
        let observed = OSAllocatedUnfairLock(initialState: [Bool]())
        client.setPointerRefusedHandler { state in observed.withLock { $0.append(state) } }
        XCTAssertTrue(client.setConnectionParams(host: "127.0.0.1", udpPort: 9876, token: token, sessionKey: key, protocolVersion: 5))

        let refusedPacket = try sealServerMessage(
            msgType: ProtocolConstants.msgPointerRefused,
            payload: Data([1]),
            key: key,
            token: token,
            counter: 1
        )
        client.processIncoming(refusedPacket)
        XCTAssertTrue(client.pointerRefused.load(ordering: .acquiring))
        let clearedPacket = try sealServerMessage(
            msgType: ProtocolConstants.msgPointerRefused,
            payload: Data([0]),
            key: key,
            token: token,
            counter: 2
        )
        client.processIncoming(clearedPacket)
        XCTAssertFalse(client.pointerRefused.load(ordering: .acquiring))
        XCTAssertEqual(observed.withLock { $0 }, [true, false])
    }

    @MainActor
    func testDimDriftWatchStepsEvery2000MsAndFadesWakeHintAt10Seconds() {
        let ticker = ManualTicker()
        let watch = DimDriftWatch(ticker: ticker)
        watch.start()
        XCTAssertEqual(ticker.starts, [2.0])
        XCTAssertEqual(watch.state.step, 0)
        XCTAssertEqual(watch.state.wakeHintOpacity, 1.0, accuracy: 0.001)

        for _ in 0 ..< 5 {
            ticker.fire()
        }
        XCTAssertEqual(watch.state.step, 5)
        XCTAssertEqual(watch.state.wakeHintOpacity, 0.0, accuracy: 0.001)
        watch.stop()
        XCTAssertEqual(watch.state.step, 0)
    }

    @MainActor
    func testControllerNamePerPcEmulationAndPadArrangeStoresRoundTrip() throws {
        let suite = try TestDefaults.fresh(self)
        let names = ControllerNameStore(defaults: suite)
        names.setName("Couch DualSense", for: "pad-1")
        XCTAssertEqual(names.name(for: "pad-1"), "Couch DualSense")
        names.setName("   ", for: "pad-1")
        XCTAssertNil(names.name(for: "pad-1"))

        let perPc = PerPcEmulationStore(defaults: suite)
        perPc.remember(.dualSenseEdge, slotId: "pad-1", connectionId: "pc-a")
        XCTAssertEqual(perPc.remembered(slotId: "pad-1", connectionId: "pc-a"), .dualSenseEdge)
        XCTAssertNil(perPc.remembered(slotId: "pad-1", connectionId: "pc-b"))

        let arrange = PadArrangeStore(defaults: suite)
        let custom = PadClusterLayout(offsetX: 25.0, offsetY: -10.0, scale: 1.2, visible: false)
        let uprightCustom = PadClusterLayout(offsetX: -12.0, offsetY: 18.0, scale: 0.9, visible: true)
        arrange.update(skin: .dualSense, orientation: .landscape, cluster: .dpad) { $0 = custom }
        arrange.update(skin: .dualSense, orientation: .upright, cluster: .dpad) { $0 = uprightCustom }
        XCTAssertEqual(arrange.arrangement(skin: .dualSense, orientation: .landscape).layout(for: .dpad), custom)
        XCTAssertEqual(arrange.arrangement(skin: .dualSense, orientation: .upright).layout(for: .dpad), uprightCustom)

        let reloaded = PadArrangeStore(defaults: suite)
        XCTAssertEqual(reloaded.arrangement(skin: .dualSense, orientation: .landscape).layout(for: .dpad), custom)
        XCTAssertEqual(reloaded.arrangement(skin: .dualSense, orientation: .upright).layout(for: .dpad), uprightCustom)

        arrange.reset(skin: .dualSense, orientation: .landscape)
        XCTAssertEqual(arrange.arrangement(skin: .dualSense, orientation: .landscape).layout(for: .dpad), .default)
        XCTAssertEqual(arrange.arrangement(skin: .dualSense, orientation: .upright).layout(for: .dpad), uprightCustom)
    }

    @MainActor
    func testPadArrangeStoreMigratesLegacyFlatSkinKeysToLandscapeWithoutAffectingUpright() throws {
        let suite = try TestDefaults.fresh(self)
        let legacyOffset = PadClusterLayout(offsetX: 16.0, offsetY: 8.0, scale: 1.1, visible: true)
        let legacyMap = [PadSkin.xbox.rawValue: PadSkinArrangement(clusters: [.leftStick: legacyOffset])]
        let encoded = try JSONEncoder().encode(legacyMap)
        suite.set(encoded, forKey: "pad_arrange_layouts_v1")

        let store = PadArrangeStore(defaults: suite)
        XCTAssertEqual(store.arrangement(skin: .xbox, orientation: .landscape).layout(for: .leftStick), legacyOffset)
        XCTAssertEqual(store.arrangement(skin: .xbox, orientation: .upright).layout(for: .leftStick), .default)
    }

    @MainActor
    func testConcurrentPathAAndPathBFromV5ClientNegotiatesCleanlyAgainstV4Satellite() async throws {
        let fixture = try SatelliteModelFixture(self)
        defer { fixture.tearDown() }
        fixture.satellite.pairingKeyHex = nil
        fixture.satellite.protocolRange = 1 ... 4
        let scanned = await fixture.scan()
        XCTAssertTrue(scanned)
        fixture.container.connectionsStore.beginPairing(serverId: fixture.serverId)
        fixture.container.connectionsStore.submitPin(fixture.serverId, pin: fixture.satellite.operatorPin)
        let live = await fixture.waitUntil { fixture.network.wifi.get(fixture.serverId)?.state == .live }
        XCTAssertTrue(live, "v5 Path A + Path B against v4 Satellite must settle on v4 cleanly")
        XCTAssertEqual(fixture.network.wifi.get(fixture.serverId)?.settledProtocolVersion, 4)
        XCTAssertNil(fixture.container.connectionsStore.openPairing)
    }

    @MainActor
    func testWrongPinBesideActivePathBStillSettlesLiveWhenOperatorApproves() async throws {
        let fixture = try SatelliteModelFixture(self)
        defer { fixture.tearDown() }
        fixture.satellite.pairingKeyHex = nil
        let scanned = await fixture.scan()
        XCTAssertTrue(scanned)

        fixture.container.connectionsStore.beginPairing(serverId: fixture.serverId)
        let filed = await fixture.waitUntil { fixture.satellite.lastClientPin != nil }
        XCTAssertTrue(filed, "Path B approval request filed before Path A wrong PIN")

        fixture.container.connectionsStore.submitPin(fixture.serverId, pin: "0000")
        let rejected = await fixture.waitUntil { fixture.container.connectionsStore.openPairing?.attempt.rejection == .wrongPin }
        XCTAssertTrue(rejected, "wrong PIN surfaced on pairing card")
        XCTAssertEqual(
            fixture.network.wifi.get(fixture.serverId)?.state,
            .linking,
            "connection must stay linking while sibling Path B poll is active"
        )

        fixture.satellite.approveClientPin()
        let live = await fixture.waitUntil { fixture.network.wifi.get(fixture.serverId)?.state == .live }
        XCTAssertTrue(live, "operator Path B approval after Path A wrong PIN must open a live session")
        let closed = await fixture.waitUntil { fixture.container.connectionsStore.openPairing == nil }
        XCTAssertTrue(closed, "pairing sheet closes once session goes live")
        XCTAssertNotNil(fixture.keyStore.pairingKeyHex(for: fixture.serverId))
    }

    private func sealServerMessage(
        msgType: UInt16,
        payload: Data,
        key: SymmetricKey,
        token: UInt32,
        counter: UInt32
    ) throws -> Data {
        let inner = PacketCodec.innerFrame(msgType: msgType, payload: payload)
        let box = try SessionCrypto.seal(inner, key: key, direction: .down, counter: counter, token: token)
        return PacketCodec.frame(token: token, counter: counter, box: box)
    }
}
