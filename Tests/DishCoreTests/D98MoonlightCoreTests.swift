// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation
import XCTest

/// Verifies D-98 clean-room Moonlight systematic Vandermonde RS video/audio
/// FEC reassemblers, AES-128-GCM framing, keyframe detection, vendor parsing,
/// DualSense adaptive trigger events, and LAN deduplication.
final class D98MoonlightCoreTests: XCTestCase {

    func testSystematicVandermondeParityMatrixMatchesGoldenVectors() {
        let m31 = GF256.vandermondeParityMatrix(dataShards: 3, parityShards: 1)
        let expected31: [UInt8] = [15, 8, 6]
        XCTAssertEqual(m31, expected31)

        let m42 = GF256.vandermondeParityMatrix(dataShards: 4, parityShards: 2)
        let expected42: [UInt8] = [119, 64, 56, 14, 199, 167, 13, 108]
        XCTAssertEqual(m42, expected42)
    }

    func testMoonlightVideoReassemblerRecoversLostShardAndDeduplicatesParity() {
        let reassembler = MoonlightVideoReassembler()
        let payloadLen = 64
        let dataShards = 3
        var payloads = makePatternShards(count: dataShards, length: payloadLen, mulA: 41, mulB: 7, add: 3)
        payloads[0][4] = 0x02 // IDR frame type
        let dataPackets = [
            makeVideoPacket(frameIndex: 10, dataShards: dataShards, shardIndex: 0, payload: payloads[0]),
            makeVideoPacket(frameIndex: 10, dataShards: dataShards, shardIndex: 1, payload: payloads[1]),
            makeVideoPacket(frameIndex: 10, dataShards: dataShards, shardIndex: 2, payload: payloads[2])
        ]
        let fecInputs = dataPackets.map { Array($0.dropFirst(MoonlightVideoPacket.rtpHeaderSize)) }
        let parity0 = makeVandermondeParityRow(shards: fecInputs, shardSize: fecInputs[0].count, row: 0, parityShards: 2)
        let parityPkt0 = makeVideoPacket(frameIndex: 10, dataShards: dataShards, shardIndex: 3, payload: parity0)

        var assembledBytes: [UInt8] = []
        var recoveredCount = 0
        var keyframe = false
        // Feed duplicate parity0 first, then shard 0 and shard 2 (shard 1 lost).
        for pkt in [parityPkt0, parityPkt0, dataPackets[0], dataPackets[2]] {
            pkt.withUnsafeBytes { raw in
                reassembler.ingest(raw) { meta, unit in
                    recoveredCount = meta.fecRecoveredShards
                    keyframe = meta.isKeyframe
                    assembledBytes = Array(unit)
                }
            }
        }
        XCTAssertEqual(recoveredCount, 1)
        XCTAssertTrue(keyframe)
        let expected = Array(payloads[0][8...]) + payloads[1] + payloads[2]
        XCTAssertEqual(assembledBytes, expected)
    }

    func testMoonlightVideoReassemblerDistinguishesPFrameFromKeyframeAndTrimsRecoveredAesGcmTail() throws {
        let keyData = Data((0 ..< 16).map { UInt8($0 + 1) })
        let key = SymmetricKey(data: keyData)
        let reassembler = MoonlightVideoReassembler(encryptionKey: keyData)

        let plainAnnexB: [UInt8] = [0x00, 0x00, 0x00, 0x01, 0x41, 0x9A, 0x22, 0x33] + Array(repeating: 0x5A, count: 80)
        let frameIndex: UInt32 = 42
        let sealed = try encryptVideoFrame(plainAnnexB, frameIndex: frameIndex, key: key)
        // Split encrypted bytes across 2 shards where shard 1 is shorter than shard 0 (padded in RS).
        let splitAt = 56
        let shard0Body = Array(sealed[0 ..< splitAt])
        let shard1Body = Array(sealed[splitAt...])
        var shard0Payload = [UInt8](repeating: 0, count: 8) + shard0Body
        shard0Payload[4] = 0x01 // P-frame!
        let lastLen = UInt16(shard1Body.count)
        shard0Payload[6] = UInt8(truncatingIfNeeded: lastLen)
        shard0Payload[7] = UInt8(truncatingIfNeeded: lastLen >> 8)

        let pkt0 = makeVideoPacket(frameIndex: frameIndex, dataShards: 2, shardIndex: 0, payload: shard0Payload)
        let pkt1 = makeVideoPacket(frameIndex: frameIndex, dataShards: 2, shardIndex: 1, payload: shard1Body)
        let raw0 = Array(pkt0.dropFirst(MoonlightVideoPacket.rtpHeaderSize))
        let raw1 = Array(pkt1.dropFirst(MoonlightVideoPacket.rtpHeaderSize))
        let shardSize = max(raw0.count, raw1.count)
        let parity0 = makeVandermondeParityRow(shards: [raw0, raw1], shardSize: shardSize, row: 0, parityShards: 1)
        let parPkt = makeVideoPacket(frameIndex: frameIndex, dataShards: 2, shardIndex: 2, payload: parity0)

        var decoded: [UInt8] = []
        var wasKeyframe = true
        // Deliver shard 0 + parity 0 (final shorter shard 1 lost and RS-recovered).
        for pkt in [pkt0, parPkt] {
            pkt.withUnsafeBytes { raw in
                reassembler.ingest(raw) { meta, unit in
                    wasKeyframe = meta.isKeyframe
                    decoded = Array(unit)
                }
            }
        }
        XCTAssertFalse(wasKeyframe, "Annex-B P-frame must not be falsely flagged as keyframe")
        XCTAssertEqual(decoded, plainAnnexB, "RS-recovered short final shard must trim via lastPayloadLen before AES-GCM")
    }

    func testMoonlightAudioRs64RecoversNonAlignedAndWrappedSequences() {
        let reassembler = MoonlightAudioReassembler()
        // Test both non-multiple-of-4 baseSeq (101) AND 16-bit wraparound (65534 -> 65535 -> 0 -> 1).
        for baseSeq in [UInt16(101), UInt16(65534)] {
            reassembler.reset()
            let opus = makePatternShards(count: 4, length: 32, mulA: 53, mulB: 11, add: 5)
            let parity0 = makeVandermondeParityRow(shards: opus, shardSize: 32, row: 0, parityShards: 2)
            let parity1 = makeVandermondeParityRow(shards: opus, shardSize: 32, row: 1, parityShards: 2)
            var delivered: [UInt16: [UInt8]] = [:]
            let packets = [
                makeAudioPacket(seq: baseSeq, payload: opus[0]),
                makeAudioPacket(seq: baseSeq &+ 2, payload: opus[2]),
                makeAudioFecPacket(row: 0, baseSeq: baseSeq, payload: parity0),
                makeAudioFecPacket(row: 1, baseSeq: baseSeq, payload: parity1)
            ]
            for pkt in packets {
                pkt.withUnsafeBytes { raw in
                    reassembler.ingest(raw) { seq, bytes, _ in
                        delivered[seq] = Array(bytes)
                    }
                }
            }
            XCTAssertEqual(delivered[baseSeq], opus[0])
            XCTAssertEqual(delivered[baseSeq &+ 1], opus[1])
            XCTAssertEqual(delivered[baseSeq &+ 2], opus[2])
            XCTAssertEqual(delivered[baseSeq &+ 3], opus[3])
        }
    }

    func testMoonlightAudioRs64ZeroesTailWhenShardSizeGrows() {
        let reassembler = MoonlightAudioReassembler()
        let opus0: [UInt8] = Array(repeating: 0xAA, count: 16)
        let opus1: [UInt8] = Array(repeating: 0xBB, count: 32)
        let opus2: [UInt8] = Array(repeating: 0xCC, count: 32)
        let opus3: [UInt8] = Array(repeating: 0xDD, count: 32)
        let parity0 = makeVandermondeParityRow(shards: [opus0, opus1, opus2, opus3], shardSize: 32, row: 0, parityShards: 2)
        var recovered: [UInt8] = []
        let packets = [
            makeAudioPacket(seq: 50, payload: opus0),
            makeAudioPacket(seq: 51, payload: opus1),
            makeAudioPacket(seq: 52, payload: opus2),
            makeAudioFecPacket(row: 0, baseSeq: 50, payload: parity0)
        ]
        for pkt in packets {
            pkt.withUnsafeBytes { raw in
                reassembler.ingest(raw) { seq, bytes, isFec in
                    if isFec, seq == 53 {
                        recovered = Array(bytes)
                    }
                }
            }
        }
        XCTAssertEqual(recovered, opus3)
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

    private func makePatternShards(count: Int, length: Int, mulA: Int, mulB: Int, add: Int) -> [[UInt8]] {
        var out: [[UInt8]] = []
        out.reserveCapacity(count)
        for sIdx in 0 ..< count {
            var shard = [UInt8](repeating: 0, count: length)
            for bIdx in 0 ..< length {
                shard[bIdx] = UInt8((sIdx * mulA + bIdx * mulB + add) & 0xFF)
            }
            out.append(shard)
        }
        return out
    }

    private func makeVandermondeParityRow(shards: [[UInt8]], shardSize: Int, row: Int, parityShards: Int) -> [UInt8] {
        let matrix = GF256.vandermondeParityMatrix(dataShards: shards.count, parityShards: parityShards)
        var parity = [UInt8](repeating: 0, count: shardSize)
        parity.withUnsafeMutableBufferPointer { dstPtr in
            guard let dstBase = dstPtr.baseAddress else { return }
            for pos in 0 ..< shards.count {
                let coeff = matrix[row * shards.count + pos]
                var padded = shards[pos]
                if padded.count < shardSize {
                    padded.append(contentsOf: repeatElement(0, count: shardSize - padded.count))
                }
                padded.withUnsafeBufferPointer { srcPtr in
                    if let srcBase = srcPtr.baseAddress {
                        GF256.mulAdd(coefficient: coeff, source: srcBase, destination: dstBase, count: shardSize)
                    }
                }
            }
        }
        return parity
    }

    private func encryptVideoFrame(_ plaintext: [UInt8], frameIndex: UInt32, key: SymmetricKey) throws -> [UInt8] {
        var iv = Data(count: 12)
        iv[0] = UInt8(truncatingIfNeeded: frameIndex)
        iv[1] = UInt8(truncatingIfNeeded: frameIndex >> 8)
        iv[2] = UInt8(truncatingIfNeeded: frameIndex >> 16)
        iv[3] = UInt8(truncatingIfNeeded: frameIndex >> 24)
        iv[10] = 0x56
        iv[11] = 0x49
        let nonce = try AES.GCM.Nonce(data: iv)
        let box = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        return Array(box.ciphertext) + Array(box.tag)
    }

    private func makeVideoPacket(frameIndex: UInt32, dataShards: Int, shardIndex: Int, payload: [UInt8]) -> Data {
        var pkt = Data(count: 12 + 16 + payload.count)
        pkt[0] = 0x80
        pkt[1] = 96
        pkt[16] = UInt8(truncatingIfNeeded: frameIndex)
        pkt[17] = UInt8(truncatingIfNeeded: frameIndex >> 8)
        pkt[18] = UInt8(truncatingIfNeeded: frameIndex >> 16)
        pkt[19] = UInt8(truncatingIfNeeded: frameIndex >> 24)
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
