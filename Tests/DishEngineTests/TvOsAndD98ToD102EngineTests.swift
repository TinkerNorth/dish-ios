// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Verifies tvOS 26 platform plumbing, UserDefaults < 100 KB storage budget,
/// Siri Remote filtering, PI audio clock-drift resampling & 5.1/7.1 Vorbis
/// channel remapping, lock-free cursor mailbox, parallel auto-probe, WoL,
/// Protocol 7 32-byte HKDF salt, and Satellite + Moonlight disconnect memory.
final class TvOsAndD98ToD102EngineTests: XCTestCase {

    // MARK: - tvOS UserDefaults Storage Budget (< 100 KB, well under 500 KB cap)

    @MainActor
    func testUserDefaultsStorageBudgetStaysFarUnderTvOsLimit() throws {
        let suiteName = "dish.test.budget.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let connStore = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore(), pins: CertPins(storage: MemoryCertPinStorage()))
        let mlStore = MoonlightHostStore(defaults: defaults)
        let quickStore = StreamQuickSettingsStore(defaults: defaults)
        let grantStore = ScreenGrantStore(defaults: defaults)
        let streamPrefs = StreamingPreferenceStore(defaults: defaults)

        for idx in 0 ..< 12 {
            let server = DiscoveredServer(
                name: "Gaming PC \(idx)",
                ip: "192.168.1.\(10 + idx)",
                machineId: "machine-\(idx)",
                macAddress: String(format: "AA:BB:CC:DD:EE:%02X", locale: ProtocolConstants.posixLocale, idx)
            )
            connStore.remember(server)
            grantStore.recordGrant(true, for: server.id)
            quickStore.update(for: server.id) {
                $0.resolution = .p4k
                $0.frameRate = .fps120
                $0.codec = .av1
            }
            mlStore.put(RememberedMoonlightHost(
                host: MoonlightHost(
                    name: "Apollo \(idx)",
                    address: "192.168.1.\(50 + idx)",
                    macAddress: String(format: "11:22:33:44:55:%02X", locale: ProtocolConstants.posixLocale, idx),
                    vendorKind: .apollo
                ),
                paired: true
            ))
        }
        streamPrefs.setTelemetryHudMode(.full)

        let dict = defaults.persistentDomain(forName: suiteName) ?? [:]
        let serialized = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        XCTAssertLessThan(
            serialized.count,
            100 * 1024,
            "UserDefaults payload (\(serialized.count) B) must stay well under 100 KB (tvOS 500 KB cap)"
        )
    }

    // MARK: - Siri Remote Filter & tvOS Adaptations

    @MainActor
    func testSiriRemoteFilterIgnoresMicroGamepadWithoutExtendedGamepad() {
        XCTAssertTrue(GameControllerInput.shouldIgnoreSystemRemote(hasExtendedGamepad: false, hasMicroGamepad: true))
        XCTAssertFalse(GameControllerInput.shouldIgnoreSystemRemote(hasExtendedGamepad: true, hasMicroGamepad: true))
        XCTAssertFalse(GameControllerInput.shouldIgnoreSystemRemote(hasExtendedGamepad: true, hasMicroGamepad: false))
    }

    func testProtocol7SessionMaterialAcceptsBoth8ByteAnd32ByteSalts() {
        let key = Data(repeating: 0x42, count: 32)
        let v6 = WifiConnectionManager.sessionMaterial(
            tokenHex: "01020304",
            saltHex: String(repeating: "ab", count: 8),
            pairingKey: key
        )
        XCTAssertNotNil(v6)

        let v7 = WifiConnectionManager.sessionMaterial(
            tokenHex: "01020304",
            saltHex: String(repeating: "cd", count: 32),
            pairingKey: key
        )
        XCTAssertNotNil(v7)

        let invalid = WifiConnectionManager.sessionMaterial(
            tokenHex: "01020304",
            saltHex: String(repeating: "ef", count: 12),
            pairingKey: key
        )
        XCTAssertNil(invalid)
    }

    // MARK: - PI Audio Clock-Drift Resampling & 5.1/7.1 Vorbis Remap

    func testAudioRingPiDriftResamplerConvergesWithoutUnderrunOrRunaway() {
        let ring = AudioRingBuffer(channels: 2, driftResamplingEnabled: true)
        let writeChunk = [Float](repeating: 0.25, count: 240 * 2)
        var readChunk = [Float](repeating: 0, count: 240 * 2)
        // Prime ~2 chunks (480 frames >= 432-frame 9 ms target)
        for _ in 0 ..< 2 {
            writeChunk.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    ring.writeInterleavedFloat32(base, frameCount: 240)
                }
            }
        }
        // Simulate 400 × 5 ms = 2 seconds where producer runs ~0.17% fast (extra 4 frames every 10 ticks).
        for tick in 0 ..< 400 {
            let produced = (tick % 10 == 0) ? 244 : 240
            let chunk = [Float](repeating: 0.25, count: produced * 2)
            chunk.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    ring.writeInterleavedFloat32(base, frameCount: produced)
                }
            }
            readChunk.withUnsafeMutableBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    _ = ring.readInterleavedFloat32(into: base, frameCount: 240)
                }
            }
        }
        XCTAssertEqual(ring.totalUnderrunFrames, 0)
        XCTAssertEqual(ring.totalOverrunFrames, 0)
        XCTAssertGreaterThan(ring.currentDriftRate, 1.0)
        XCTAssertLessThanOrEqual(ring.bufferedFrames, 960, "PI drift resampler must keep fill bounded near 9 ms target")
    }

    func testVorbisToCoreAudioChannelRemap51And71() {
        // 5.1 Vorbis [FL, FC, FR, RL, RR, LFE] -> CoreAudio [FL, FR, FC, LFE, RL, RR]
        var pcm51: [Float] = [1, 2, 3, 4, 5, 6]
        pcm51.withUnsafeMutableBufferPointer { ptr in
            if let base = ptr.baseAddress {
                AudioChannelRemap.remapVorbisToCoreAudioInPlace(base, frameCount: 1, channels: 6)
            }
        }
        XCTAssertEqual(pcm51, [1, 3, 2, 6, 4, 5])

        // 7.1 Vorbis [FL, FC, FR, SL, SR, RL, RR, LFE] -> CoreAudio MPEG_7_1_C [FL, FR, FC, LFE, SL, SR, RL, RR]
        var pcm71: [Float] = [1, 2, 3, 4, 5, 6, 7, 8]
        pcm71.withUnsafeMutableBufferPointer { ptr in
            if let base = ptr.baseAddress {
                AudioChannelRemap.remapVorbisToCoreAudioInPlace(base, frameCount: 1, channels: 8)
            }
        }
        XCTAssertEqual(pcm71, [1, 3, 2, 8, 4, 5, 6, 7])
    }

    // MARK: - Lock-Free Cursor Mailbox & Shape Reassembly

    func testCursorStateMailboxAssemblesCustomShapeLockFree() {
        let mailbox = CursorStateMailbox()
        let assembler = CursorShapeAssembler()
        let rgba = Data(repeating: 0xFF, count: 4 * 4 * 4)
        let part0 = rgba.prefix(32)
        let part1 = rgba.suffix(32)
        assembler.ingest(
            MediaCursorPacket(
                flags: MediaFlags.cursorVisible | MediaFlags.cursorHasShape,
                shapeGen: 3,
                x: 400,
                y: 250,
                hotspotX: 2,
                hotspotY: 3,
                shapeChunk: MediaCursorShapeChunk(width: 4, height: 4, chunkIndex: 0, chunkTotal: 2, bytes: part0)
            ),
            into: mailbox
        )
        XCTAssertNil(mailbox.takePendingBitmap())
        assembler.ingest(
            MediaCursorPacket(
                flags: MediaFlags.cursorVisible | MediaFlags.cursorHasShape,
                shapeGen: 3,
                x: 410,
                y: 260,
                hotspotX: 2,
                hotspotY: 3,
                shapeChunk: MediaCursorShapeChunk(width: 4, height: 4, chunkIndex: 1, chunkTotal: 2, bytes: part1)
            ),
            into: mailbox
        )
        let state = mailbox.readState()
        XCTAssertTrue(state.visible)
        XCTAssertEqual(state.x, 410)
        XCTAssertEqual(state.y, 260)
        let bitmap = mailbox.takePendingBitmap()
        XCTAssertEqual(bitmap?.width, 4)
        XCTAssertEqual(bitmap?.height, 4)
        XCTAssertEqual(bitmap?.rgbaBytes, rgba)
    }

    // MARK: - Parallel Auto-Probe (< 800 ms), Wake-on-LAN & Disconnect Memory

    func testHostAutoProbeRanksSatelliteOverMoonlightWithinBudget() async {
        let prober = HostAutoProbe(
            satelliteProbe: { host, port in
                AutoProbeHit(protocolKind: .satellite, softwareKind: .satellite, address: host, port: port, hostname: "Desk")
            },
            moonlightProbe: { host, port in
                AutoProbeHit(protocolKind: .moonlight, softwareKind: .apollo, address: host, port: port, hostname: "Desk")
            },
            punktfunkProbe: { _, _ in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return nil
            }
        )
        let result = await prober.probe(host: "192.168.1.50", budgetMs: 150)
        XCTAssertEqual(result.hits.count, 2)
        XCTAssertEqual(result.preferred?.protocolKind, .satellite)
        XCTAssertLessThan(result.elapsedMs, 800)
    }

    func testWakeOnLanMagicPacketAndBroadcastTargets() {
        let packet = WakeOnLan.magicPacket(macAddress: "aa-bb-cc-dd-ee-ff")
        XCTAssertEqual(packet?.count, 102)
        XCTAssertEqual(packet?.prefix(6), Data(repeating: 0xFF, count: 6))
        XCTAssertEqual(packet?[6 ..< 12], Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]))
        XCTAssertNil(WakeOnLan.magicPacket(macAddress: "00:00:00:00:00:00"))
        XCTAssertEqual(WakeOnLan.broadcastTargets(lastKnownIp: "192.168.1.42"), ["255.255.255.255", "192.168.1.255"])
    }

    @MainActor
    func testMoonlightExplicitDisconnectNeverAutoReconnectsOnPassiveControllerWake() throws {
        let suiteName = "dish.test.ml.disconnect.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MoonlightHostStore(defaults: defaults)
        let host = MoonlightHost(name: "ApolloPC", address: "192.168.1.88", vendorKind: .apollo)
        store.put(RememberedMoonlightHost(host: host, paired: true))

        let manager = MoonlightConnectionManager(
            store: store,
            gateway: MoonlightGateway(identity: nil, pins: CertPins(storage: MemoryCertPinStorage())),
            identity: nil
        )
        let req1 = MoonlightPadRequest(
            slotId: "pad-1",
            announced: MoonlightAnnouncedPad(type: MoonlightControllerType.xbox, capabilities: 0, supportedButtons: 0)
        )
        manager.disconnect(hostId: host.id, suppressAutoReconnect: true)
        XCTAssertTrue(manager.userDisconnectedHosts.contains(host.id))

        // Passive controller wake / re-attach calling applyDesired MUST NOT lift disconnect memory!
        manager.applyDesired([host.id: [req1]])
        XCTAssertTrue(manager.userDisconnectedHosts.contains(host.id))

        // Foreground resume MUST NOT lift disconnect memory!
        manager.resumeInForeground()
        XCTAssertTrue(manager.userDisconnectedHosts.contains(host.id))

        // Only explicit user retrySessions / Connect / Bind lifts disconnect memory!
        manager.retrySessions(hostId: host.id)
        XCTAssertFalse(manager.userDisconnectedHosts.contains(host.id))
    }

    @MainActor
    func testTelemetryHudModePersistsAndMigratesLegacyBool() throws {
        let suiteName = "dish.test.hud.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: StreamingPreferenceStore.playTelemetryHudKey)
        let migrated = StreamingPreferenceStore(defaults: defaults)
        XCTAssertEqual(migrated.state.telemetryHudMode, .full)
        XCTAssertTrue(migrated.state.playTelemetryHudEnabled)

        migrated.setTelemetryHudMode(.compact)
        let reloaded = StreamingPreferenceStore(defaults: defaults)
        XCTAssertEqual(reloaded.state.telemetryHudMode, .compact)
        XCTAssertTrue(reloaded.state.playTelemetryHudEnabled)

        reloaded.setTelemetryHudMode(.off)
        XCTAssertEqual(StreamingPreferenceStore(defaults: defaults).state.telemetryHudMode, .off)
    }
}

private final class MemoryCertPinStorage: CertPinStorage {
    private let box = TrackedLock<[String: String]>([:], "test.certPins")
    func load() -> [String: String] {
        box.withLock { $0 }
    }

    func save(_ pins: [String: String]) {
        box.withLock { $0 = pins }
    }
}
