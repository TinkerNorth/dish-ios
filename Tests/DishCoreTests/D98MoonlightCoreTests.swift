// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

/// Verifies D-98 clean-room Moonlight RTP video/audio FEC reassemblers,
/// vendor detection, DualSense adaptive trigger events, and LAN deduplication.
final class D98MoonlightCoreTests: XCTestCase {

    func testMoonlightVideoReassemblerRecoversLostShardWithSimdFec() {
        let reassembler = MoonlightVideoReassembler()
        let shardSize = 64
        let dataShards = 3
        var shards: [[UInt8]] = (0 ..< dataShards).map { sIdx in
            (0 ..< shardSize).map { byteIdx in UInt8((sIdx * 41 + byteIdx * 7 + 3) & 0xFF) }
        }
        shards[0][4] = 0x02
        let parity = makeVideoParityRow(shards: shards, shardSize: shardSize, row: 0)
        var assembledBytes: [UInt8] = []
        var recoveredCount = 0
        let packets = [
            makeVideoPacket(dataShards: dataShards, shardIndex: 0, payload: shards[0]),
            makeVideoPacket(dataShards: dataShards, shardIndex: 2, payload: shards[2]),
            makeVideoPacket(dataShards: dataShards, shardIndex: 3, payload: parity)
        ]
        for pkt in packets {
            pkt.withUnsafeBytes { raw in
                reassembler.ingest(raw) { meta, unit in
                    recoveredCount = meta.fecRecoveredShards
                    assembledBytes = Array(unit)
                }
            }
        }
        XCTAssertEqual(recoveredCount, 1)
        let expectedPayload = Array(shards[0][8...]) + shards[1] + shards[2]
        XCTAssertEqual(assembledBytes, expectedPayload)
    }

    func testMoonlightAudioRs64RecoversTwoLostOpusPackets() {
        let reassembler = MoonlightAudioReassembler()
        let pktLen = 32
        let opus: [[UInt8]] = (0 ..< 4).map { idx in
            (0 ..< pktLen).map { byteIdx in UInt8((idx * 53 + byteIdx * 11 + 5) & 0xFF) }
        }
        let parity0 = makeVideoParityRow(shards: opus, shardSize: pktLen, row: 0)
        let parity1 = makeVideoParityRow(shards: opus, shardSize: pktLen, row: 1)
        var delivered: [UInt16: [UInt8]] = [:]
        let packets = [
            makeAudioPacket(seq: 100, payload: opus[0]),
            makeAudioPacket(seq: 102, payload: opus[2]),
            makeAudioFecPacket(row: 0, baseSeq: 100, payload: parity0),
            makeAudioFecPacket(row: 1, baseSeq: 100, payload: parity1)
        ]
        for pkt in packets {
            pkt.withUnsafeBytes { raw in
                reassembler.ingest(raw) { seq, bytes, _ in
                    delivered[seq] = Array(bytes)
                }
            }
        }
        XCTAssertEqual(delivered[100], opus[0])
        XCTAssertEqual(delivered[101], opus[1])
        XCTAssertEqual(delivered[102], opus[2])
        XCTAssertEqual(delivered[103], opus[3])
    }

    func testMoonlightVendorDetectionAndAdaptiveTriggerEvent() {
        let xml = """
        <root status_code="200">
            <hostname>LivingRoom</hostname>
            <uniqueid>abc</uniqueid>
            <PairStatus>1</PairStatus>
            <ApolloVersion>0.3.2</ApolloVersion>
            <ServerCodecModeSupport>197377</ServerCodecModeSupport>
            <mac>aa-bb-cc-dd-ee-ff</mac>
        </root>
        """
        let info = MoonlightXml.serverInfo(xml)
        XCTAssertEqual(info?.vendorKind, .apollo)
        XCTAssertEqual(info?.supportsVirtualDisplay, true)
        XCTAssertEqual(info?.codecSupport.supportsAv1, true)
        XCTAssertEqual(info?.codecSupport.supportsHdr10, true)

        var triggerPkt = Data(count: 4 + 25)
        triggerPkt[0] = 0x03
        triggerPkt[1] = 0x55
        triggerPkt[4] = 1
        triggerPkt[6] = 3
        triggerPkt[7] = 2
        triggerPkt[8] = 6
        if case let .adaptiveTriggers(ctrl, flags, leftType, rightType, left, right) = decodeMoonlightEvent(triggerPkt) {
            XCTAssertEqual(ctrl, 1)
            XCTAssertEqual(flags, 3)
            XCTAssertEqual(leftType, 2)
            XCTAssertEqual(rightType, 6)
            XCTAssertEqual(left.count, 10)
            XCTAssertEqual(right.count, 10)
        } else {
            XCTFail("Expected adaptiveTriggers event")
        }
    }

    func testLanDeduplicationCollapsesSatelliteApolloAndPunktfunkIntoOnePc() {
        let deduped = deduplicateDiscoveredHosts([
            DiscoveredHostCandidate(
                id: "ml:1",
                name: "DeskPC",
                ip: "192.168.1.50",
                macAddress: "AA:BB:CC:DD:EE:FF",
                protocolKind: .moonlight,
                softwareKind: .apollo,
                paired: false
            ),
            DiscoveredHostCandidate(
                id: "mid:sat1",
                name: "DeskPC",
                ip: "192.168.1.50",
                macAddress: "aa-bb-cc-dd-ee-ff",
                protocolKind: .satellite,
                softwareKind: .satellite,
                paired: true
            ),
            DiscoveredHostCandidate(
                id: "pf:1",
                name: "DeskPC",
                ip: "192.168.1.50",
                macAddress: "aabbccddeeff",
                protocolKind: .punktfunk,
                softwareKind: .punktfunk,
                paired: false
            )
        ])
        XCTAssertEqual(deduped.count, 1)
        XCTAssertEqual(deduped[0].activeProtocol, .satellite)
        XCTAssertEqual(deduped[0].availableProtocols, [.satellite, .punktfunk, .moonlight])
    }

    private func makeVideoParityRow(shards: [[UInt8]], shardSize: Int, row: Int) -> [UInt8] {
        var parity = [UInt8](repeating: 0, count: shardSize)
        parity.withUnsafeMutableBufferPointer { dstPtr in
            for pos in 0 ..< shards.count {
                let coeff = GF256.parityCoefficient(row: row, position: pos)
                shards[pos].withUnsafeBufferPointer { srcPtr in
                    if let srcBase = srcPtr.baseAddress, let dstBase = dstPtr.baseAddress {
                        GF256.mulAdd(coefficient: coeff, source: srcBase, destination: dstBase, count: shardSize)
                    }
                }
            }
        }
        return parity
    }

    private func makeVideoPacket(dataShards: Int, shardIndex: Int, payload: [UInt8]) -> Data {
        var pkt = Data(count: 12 + 16 + payload.count)
        pkt[0] = 0x80
        pkt[1] = 96
        pkt[16] = 10
        pkt[20] = MoonlightVideoPacket.flagContainsPicData
        let fecInfo = UInt32(dataShards << 22) | UInt32(shardIndex << 12) | UInt32(20 << 4)
        pkt[24] = UInt8(truncatingIfNeeded: fecInfo)
        pkt[25] = UInt8(truncatingIfNeeded: fecInfo >> 8)
        pkt[26] = UInt8(truncatingIfNeeded: fecInfo >> 16)
        pkt[27] = UInt8(truncatingIfNeeded: fecInfo >> 24)
        pkt.replaceSubrange(28 ..< (28 + payload.count), with: payload)
        return pkt
    }

    private func makeAudioPacket(seq: UInt16, payload: [UInt8]) -> Data {
        var pkt = Data(count: 12 + payload.count)
        pkt[0] = 0x80
        pkt[1] = MoonlightAudioPacket.opusPayloadType
        pkt[2] = UInt8(seq >> 8)
        pkt[3] = UInt8(seq & 0xFF)
        pkt.replaceSubrange(12 ..< pkt.count, with: payload)
        return pkt
    }

    private func makeAudioFecPacket(row: Int, baseSeq: UInt16, payload: [UInt8]) -> Data {
        var pkt = Data(count: 24 + payload.count)
        pkt[0] = 0x80
        pkt[1] = MoonlightAudioPacket.fecPayloadType
        pkt[12] = UInt8(row)
        pkt[13] = MoonlightAudioPacket.opusPayloadType
        pkt[14] = UInt8(baseSeq >> 8)
        pkt[15] = UInt8(baseSeq & 0xFF)
        pkt.replaceSubrange(24 ..< pkt.count, with: payload)
        return pkt
    }
}
