// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation
import XCTest

/// Verifies every byte of `Tests/DishCoreTests/Fixtures/screen-v1.json`
/// (copied verbatim from `satellite/tests/fixtures/screen-vectors/screen-v1.json`).
final class ScreenVectorTests: XCTestCase {

    private var vectors: VectorRoot!

    override func setUpWithError() throws {
        let fixturesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/screen-v1.json")
        let data = try Data(contentsOf: fixturesDir)
        vectors = try JSONDecoder().decode(VectorRoot.self, from: data)
    }

    func testKeysAndViewerTagMatchReferenceByteForByte() throws {
        let pairingKey = try hexBytes(vectors.keys.pairingKey)
        let streamSalt = try hexBytes(vectors.keys.streamSalt)
        let viewerSalt = try hexBytes(vectors.keys.viewerSalt)
        let up = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            streamId: vectors.keys.streamId,
            direction: .up
        )
        let down = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKey,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            streamId: vectors.keys.streamId,
            direction: .down
        )
        XCTAssertEqual(keyHex(up), vectors.keys.up)
        XCTAssertEqual(keyHex(down), vectors.keys.down)
        XCTAssertEqual(MediaCrypto.viewerTagHex(viewerSalt: viewerSalt), vectors.keys.viewerTag)
    }

    func testEveryDatagramSealsOpensAndRoundTripsWireCodec() throws {
        let upKey = try SymmetricKey(data: hexBytes(vectors.keys.up))
        let downKey = try SymmetricKey(data: hexBytes(vectors.keys.down))
        XCTAssertEqual(vectors.datagrams.count, 34)
        for entry in vectors.datagrams {
            let aead = try XCTUnwrap(MediaAead(rawValue: entry.aead), entry.name)
            let key = entry.direction == "up" ? upKey : downKey
            let inner = try hexBytes(entry.inner)
            let expectedDatagram = try hexBytes(entry.datagram)

            let sealed = try MediaCrypto.seal(
                aead: aead,
                key: key,
                streamId: vectors.keys.streamId,
                packetNumber: entry.packetNumber,
                plaintext: inner
            )
            XCTAssertEqual(sealed, expectedDatagram, "\(entry.name) (\(entry.aead)) seal mismatch")

            let opened = try MediaCrypto.open(aead: aead, key: key, datagram: expectedDatagram)
            XCTAssertEqual(opened.header.streamId, vectors.keys.streamId, entry.name)
            XCTAssertEqual(opened.header.packetNumber, entry.packetNumber, entry.name)
            XCTAssertEqual(opened.plaintext, inner, "\(entry.name) (\(entry.aead)) open mismatch")

            try assertInnerCodecRoundTrip(entry: entry, inner: inner)
        }
    }

    func testEveryShardPlanMatchesReference() throws {
        XCTAssertEqual(vectors.plans.count, 15)
        for entry in vectors.plans {
            let plan = try XCTUnwrap(ShardPlan(frameBytes: entry.frameBytes, shardLimit: entry.shardLimit))
            XCTAssertEqual(plan.dataShards, entry.dataShards)
            XCTAssertEqual(plan.shardSize, entry.shardSize)
            XCTAssertEqual(plan.blocks, entry.blocks)
            XCTAssertEqual(plan.blockData, entry.blockData)
        }
    }

    func testEveryParityRowMatchesReferenceByteForByte() throws {
        XCTAssertEqual(vectors.parity.count, 5)
        for entry in vectors.parity {
            let data = try entry.data.map { try [UInt8](hexBytes($0)) }
            XCTAssertEqual(data.count, entry.blockDataShards)
            for row in entry.rows {
                let computed = GF256.parityRow(dataShards: data, shardSize: entry.shardSize, row: row.row)
                XCTAssertEqual(hexLower(computed), row.parity, "block=\(entry.blockDataShards) row=\(row.row)")
            }
        }
    }

    func testEveryRebuildRecoversOriginalDataSha256() throws {
        XCTAssertEqual(vectors.rebuilds.count, 4)
        for entry in vectors.rebuilds {
            let lost = Set(entry.lostPositions)
            var dataHave: [Int: [UInt8]] = [:]
            for position in 0 ..< entry.blockDataShards where !lost.contains(position) {
                dataHave[position] = patternBytes(length: entry.shardSize, seed: entry.seed + position)
            }
            var parityHave: [Int: [UInt8]] = [:]
            for row in entry.parity {
                parityHave[row.row] = try [UInt8](hexBytes(row.parity))
            }
            let rebuilt = try ShardRebuild.rebuildBlock(
                blockSize: entry.blockDataShards,
                shardSize: entry.shardSize,
                dataHave: dataHave,
                parityHave: parityHave
            )
            let joined = Data(rebuilt.flatMap(\.self))
            XCTAssertEqual(sha256Hex(joined), entry.dataSha256, "block=\(entry.blockDataShards)")
        }
    }

    func testEveryFlightProducesIdenticalShardsDatagramsAndReassembles() throws {
        let downKey = try SymmetricKey(data: hexBytes(vectors.keys.down))
        XCTAssertEqual(vectors.flights.count, 4)
        for flight in vectors.flights {
            let aead = try XCTUnwrap(MediaAead(rawValue: flight.aead), flight.name)
            let frameData = Data(patternBytes(length: flight.frameBytes, seed: flight.seed))
            let plan = try XCTUnwrap(ShardPlan(frameBytes: flight.frameBytes, shardLimit: flight.shardLimit))
            XCTAssertEqual(plan.dataShards, flight.dataShards, flight.name)
            XCTAssertEqual(plan.shardSize, flight.shardSize, flight.name)
            XCTAssertEqual(plan.blocks, flight.blocks, flight.name)
            XCTAssertEqual(plan.blockData, flight.blockData, flight.name)

            let shards = plan.flightShards(frame: frameData, parityShards: flight.parityShards)
            XCTAssertEqual(sha256Hex(Data(shards.flatMap(\.self))), flight.shardsSha256, flight.name)

            let datagrams = try sealFlightDatagrams(flight: flight, aead: aead, key: downKey, plan: plan, shards: shards)
            XCTAssertEqual(sha256Hex(Data(datagrams.flatMap(\.self))), flight.datagramsSha256, flight.name)
            XCTAssertEqual(hexLower(datagrams[0]), flight.firstDatagram, flight.name)
            XCTAssertEqual(hexLower(datagrams[datagrams.count - 1]), flight.lastDatagram, flight.name)

            try assertFlightReassembles(flight: flight, aead: aead, key: downKey, datagrams: datagrams, expectedFrame: frameData)
        }
    }

    func testEveryRepairReportAndRepairShardMatchesReference() throws {
        let upKey = try SymmetricKey(data: hexBytes(vectors.keys.up))
        let downKey = try SymmetricKey(data: hexBytes(vectors.keys.down))
        XCTAssertEqual(vectors.repairs.count, 3)
        for repair in vectors.repairs {
            let flight = try XCTUnwrap(vectors.flights.first { $0.name == repair.flight }, repair.name)
            let aead = try XCTUnwrap(MediaAead(rawValue: repair.aead), repair.name)
            let reportBytes = try hexBytes(repair.report)
            let parsed = try XCTUnwrap(ScreenWire.parseReport(reportBytes), repair.name)
            XCTAssertEqual(ScreenWire.encodeReport(parsed), reportBytes, repair.name)

            let sealedReport = try MediaCrypto.seal(
                aead: aead,
                key: upKey,
                streamId: vectors.keys.streamId,
                packetNumber: repair.reportPacketNumber,
                plaintext: reportBytes
            )
            XCTAssertEqual(hexLower(sealedReport), repair.reportDatagram, repair.name)

            let plan = try XCTUnwrap(ShardPlan(frameBytes: flight.frameBytes, shardLimit: flight.shardLimit))
            let frameData = Data(patternBytes(length: flight.frameBytes, seed: flight.seed))
            let generated = plan.repairShards(
                frame: frameData,
                parityShards: flight.parityShards,
                needed: parsed.needed.map(Int.init)
            )
            try assertRepairShardsMatch(
                generated: generated,
                flight: flight,
                repair: repair,
                aead: aead,
                downKey: downKey
            )
        }
    }

    private func assertRepairShardsMatch(
        generated: [ShardPlan.RepairShard],
        flight: VectorFlight,
        repair: VectorRepair,
        aead: MediaAead,
        downKey: SymmetricKey
    ) throws {
        XCTAssertEqual(generated.count, repair.shards.count, repair.name)
        for (index, item) in generated.enumerated() {
            let expected = repair.shards[index]
            XCTAssertEqual(item.shard, expected.shard, repair.name)
            XCTAssertEqual(item.block, expected.block, repair.name)
            XCTAssertEqual(item.row, expected.row, repair.name)
            let video = MediaVideoPacket(
                flags: repair.flags,
                frame: flight.frame,
                refFrame: flight.refFrame,
                frameBytes: UInt32(flight.frameBytes),
                dataShards: UInt16(flight.dataShards),
                parityShards: UInt16(flight.parityShards),
                shard: UInt16(item.shard),
                sendTimeUs: repair.sendTimeUsBase + UInt32(index) * repair.sendTimeUsStep,
                captureAgeUs: repair.captureAgeUs,
                payload: Data(item.bytes)
            )
            let datagram = try MediaCrypto.seal(
                aead: aead,
                key: downKey,
                streamId: vectors.keys.streamId,
                packetNumber: repair.firstPacketNumber + UInt64(index),
                plaintext: ScreenWire.encodeVideo(video)
            )
            XCTAssertEqual(hexLower(datagram), expected.datagram, "\(repair.name) shard \(item.shard)")
        }
    }

    // MARK: - Helpers

    private func sealFlightDatagrams(
        flight: VectorFlight,
        aead: MediaAead,
        key: SymmetricKey,
        plan: ShardPlan,
        shards: [[UInt8]]
    ) throws -> [Data] {
        try shards.enumerated().map { index, shard in
            let video = MediaVideoPacket(
                flags: flight.flags,
                frame: flight.frame,
                refFrame: flight.refFrame,
                frameBytes: UInt32(flight.frameBytes),
                dataShards: UInt16(plan.dataShards),
                parityShards: UInt16(flight.parityShards),
                shard: UInt16(index),
                sendTimeUs: flight.sendTimeUsBase + UInt32(index) * flight.sendTimeUsStep,
                captureAgeUs: flight.captureAgeUs,
                payload: Data(shard)
            )
            return try MediaCrypto.seal(
                aead: aead,
                key: key,
                streamId: vectors.keys.streamId,
                packetNumber: flight.firstPacketNumber + UInt64(index),
                plaintext: ScreenWire.encodeVideo(video)
            )
        }
    }

    private func assertFlightReassembles(
        flight: VectorFlight,
        aead: MediaAead,
        key: SymmetricKey,
        datagrams: [Data],
        expectedFrame: Data
    ) throws {
        var store = FrameStore()
        if flight.refFrame != 0 {
            // Seed reference frame as submitted so P-frame is decodable.
            let seedPacket = MediaVideoPacket(
                flags: MediaFlags.videoKeyframe,
                frame: flight.refFrame,
                refFrame: 0,
                frameBytes: 4,
                dataShards: 1,
                parityShards: 0,
                shard: 0,
                sendTimeUs: 1,
                captureAgeUs: 1,
                payload: Data([1, 2, 3, 4])
            )
            _ = store.ingestVideo(seedPacket, arrivalUs: 100)
        }
        // Drop the first two data shards to force Reed-Solomon recovery from parity.
        var assembled: [AssembledFrame] = []
        for (index, datagram) in datagrams.enumerated() where index >= min(2, flight.parityShards) {
            let opened = try MediaCrypto.open(aead: aead, key: key, datagram: datagram)
            guard case let .video(video) = ScreenWire.parseDownlink(opened.plaintext) else {
                XCTFail("expected VIDEO in \(flight.name)")
                return
            }
            assembled.append(contentsOf: store.ingestVideo(video, arrivalUs: UInt64(10000 + index * 10)))
        }
        XCTAssertEqual(assembled.count, 1, flight.name)
        XCTAssertEqual(assembled.first?.bytes, expectedFrame, "\(flight.name) reassembled bytes mismatch")
    }

    private func assertInnerCodecRoundTrip(entry: VectorDatagram, inner: Data) throws {
        if entry.direction == "down" {
            let message = try XCTUnwrap(ScreenWire.parseDownlink(inner), entry.name)
            switch message {
            case let .pong(pkt): XCTAssertEqual(ScreenWire.encodePong(pkt), inner, entry.name)
            case let .probe(pkt):
                let expectedDatagramBytes = MediaCrypto.clearHeaderBytes + inner.count + MediaCrypto.authTagBytes
                XCTAssertEqual(ScreenWire.encodeProbe(probeId: pkt.probeId, token: pkt.token, datagramBytes: expectedDatagramBytes), inner)
            case let .idle(pkt): XCTAssertEqual(ScreenWire.encodeIdle(pkt), inner, entry.name)
            case let .end(pkt): XCTAssertEqual(ScreenWire.encodeEnd(reason: pkt.reasonByte), inner, entry.name)
            case let .audio(pkt): XCTAssertEqual(ScreenWire.encodeAudio(pkt), inner, entry.name)
            default: XCTFail("unexpected downlink kind for \(entry.name)")
            }
        } else if entry.name.hasPrefix("report") {
            let parsed = try XCTUnwrap(ScreenWire.parseReport(inner), entry.name)
            XCTAssertEqual(ScreenWire.encodeReport(parsed), inner, entry.name)
        } else if entry.name == "ping" {
            let seq = inner.withUnsafeBytes { loadU32BE($0, at: 4) }
            let time = inner.withUnsafeBytes { loadU64BE($0, at: 8) }
            XCTAssertEqual(ScreenWire.encodePing(seq: seq, clientTimeUs: time), inner)
        } else if entry.name.hasPrefix("probe-ack") {
            let probeId = inner.withUnsafeBytes { loadU16BE($0, at: 2) }
            let size = inner.withUnsafeBytes { loadU16BE($0, at: 4) }
            let token = Data(inner.dropFirst(6))
            XCTAssertEqual(ScreenWire.encodeProbeAck(probeId: probeId, datagramBytes: size, token: token), inner)
        }
    }
}

// MARK: - Vector JSON schema & test helpers

private struct VectorRoot: Decodable {
    let keys: VectorKeys
    let datagrams: [VectorDatagram]
    let plans: [VectorPlan]
    let parity: [VectorParity]
    let rebuilds: [VectorRebuild]
    let flights: [VectorFlight]
    let repairs: [VectorRepair]
}

private struct VectorKeys: Decodable {
    let pairingKey: String
    let streamSalt: String
    let viewerSalt: String
    let viewerTag: String
    let streamId: UInt32
    let up: String
    let down: String
}

private struct VectorDatagram: Decodable {
    let name: String
    let aead: String
    let direction: String
    let packetNumber: UInt64
    let inner: String
    let datagram: String
}

private struct VectorPlan: Decodable {
    let frameBytes: Int
    let shardLimit: Int
    let dataShards: Int
    let shardSize: Int
    let blocks: Int
    let blockData: [Int]
}

private struct VectorParityRow: Decodable {
    let row: Int
    let parity: String
}

private struct VectorParity: Decodable {
    let blockDataShards: Int
    let shardSize: Int
    let data: [String]
    let rows: [VectorParityRow]
}

private struct VectorRebuild: Decodable {
    let blockDataShards: Int
    let shardSize: Int
    let seed: Int
    let lostPositions: [Int]
    let parity: [VectorParityRow]
    let dataSha256: String
}

private struct VectorFlight: Decodable {
    let name: String
    let aead: String
    let frameBytes: Int
    let seed: Int
    let shardLimit: Int
    let parityShards: Int
    let flags: UInt8
    let frame: UInt32
    let refFrame: UInt32
    let firstPacketNumber: UInt64
    let sendTimeUsBase: UInt32
    let sendTimeUsStep: UInt32
    let captureAgeUs: UInt32
    let dataShards: Int
    let shardSize: Int
    let blocks: Int
    let blockData: [Int]
    let shardsSha256: String
    let datagramsSha256: String
    let firstDatagram: String
    let lastDatagram: String
}

private struct VectorRepairShard: Decodable {
    let shard: Int
    let block: Int
    let row: Int
    let datagram: String
}

private struct VectorRepair: Decodable {
    let name: String
    let flight: String
    let aead: String
    let reportPacketNumber: UInt64
    let report: String
    let reportDatagram: String
    let flags: UInt8
    let firstPacketNumber: UInt64
    let sendTimeUsBase: UInt32
    let sendTimeUsStep: UInt32
    let captureAgeUs: UInt32
    let shards: [VectorRepairShard]
}

private func patternBytes(length: Int, seed: Int) -> [UInt8] {
    (0 ..< length).map { index in
        UInt8(((index * 131) + ((index >> 8) * 17) + seed) & 0xFF)
    }
}

private func hexBytes(_ hex: String) throws -> Data {
    var out = Data(capacity: hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        let byte = try XCTUnwrap(UInt8(hex[index ..< next], radix: 16), "bad hex \(hex)")
        out.append(byte)
        index = next
    }
    return out
}

private func hexLower(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", locale: ProtocolConstants.posixLocale, $0) }.joined()
}

private func keyHex(_ key: SymmetricKey) -> String {
    key.withUnsafeBytes { hexLower($0) }
}

private func sha256Hex(_ data: Data) -> String {
    hexLower(SHA256.hash(data: data))
}
