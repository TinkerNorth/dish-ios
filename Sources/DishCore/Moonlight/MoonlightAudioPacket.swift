// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CommonCrypto
import Foundation

/// Clean-room Moonlight RTP audio packet parser, RS(6,4) GF(2^8) FEC
/// reassembler, and optional AES-128-CBC (`SS_ENC_AUDIO`) decryptor for
/// `UDP 48000` 5 ms Opus packets (2.0 / 5.1 / 7.1, LGPL-3.0-or-later).
package enum MoonlightAudioPacket {
    package static let rtpHeaderSize = 12
    package static let fecHeaderSize = 12
    package static let opusPayloadType: UInt8 = 97
    package static let fecPayloadType: UInt8 = 127
    package static let dataShardsPerGroup = 4
    package static let parityShardsPerGroup = 2
    package static let maxPacketBytes = 1500

    package struct RtpHeader: Equatable, Sendable {
        package let payloadType: UInt8
        package let sequence: UInt16
        package let timestamp: UInt32
        package let ssrc: UInt32
    }

    package struct FecHeader: Equatable, Sendable {
        package let shardIndex: Int
        package let payloadType: UInt8
        package let baseSequence: UInt16
        package let baseTimestamp: UInt32
        package let ssrc: UInt32
    }

    package static func parseRtp(_ datagram: UnsafeRawBufferPointer) -> RtpHeader? {
        guard datagram.count >= rtpHeaderSize else { return nil }
        return RtpHeader(
            payloadType: datagram[1] & 0x7F,
            sequence: (UInt16(datagram[2]) << 8) | UInt16(datagram[3]),
            timestamp: readU32BE(datagram, at: 4),
            ssrc: readU32BE(datagram, at: 8)
        )
    }

    package static func parseFecHeader(_ datagram: UnsafeRawBufferPointer) -> FecHeader? {
        guard datagram.count >= rtpHeaderSize + fecHeaderSize else { return nil }
        let off = rtpHeaderSize
        return FecHeader(
            shardIndex: Int(datagram[off]),
            payloadType: datagram[off + 1],
            baseSequence: (UInt16(datagram[off + 2]) << 8) | UInt16(datagram[off + 3]),
            baseTimestamp: readU32BE(datagram, at: off + 4),
            ssrc: readU32BE(datagram, at: off + 8)
        )
    }

    /// Decrypts optional `SS_ENC_AUDIO` AES-128-CBC ciphertext into `output`.
    /// IV is 16 bytes: big-endian `rikeyId + sequence` in bytes 0..3 followed by zeros.
    package static func decryptAesCbc(
        ciphertext: UnsafeRawPointer,
        count: Int,
        sequence: UInt16,
        rikey: Data,
        rikeyId: Int32,
        into output: inout [UInt8]
    ) -> Int? {
        guard rikey.count == kCCKeySizeAES128, count > 0, count % kCCBlockSizeAES128 == 0 else { return nil }
        if output.count < count + kCCBlockSizeAES128 {
            output = [UInt8](repeating: 0, count: count + kCCBlockSizeAES128)
        }
        let ivWord = UInt32(bitPattern: rikeyId) &+ UInt32(sequence)
        var iv: [UInt8] = [
            UInt8(truncatingIfNeeded: ivWord >> 24),
            UInt8(truncatingIfNeeded: ivWord >> 16),
            UInt8(truncatingIfNeeded: ivWord >> 8),
            UInt8(truncatingIfNeeded: ivWord),
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        ]
        var outBytes = 0
        let status: CCCryptorStatus = rikey.withUnsafeBytes { keyRaw in
            output.withUnsafeMutableBytes { outRaw in
                CCCrypt(
                    CCOperation(kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmAES128),
                    CCOptions(kCCOptionPKCS7Padding),
                    keyRaw.baseAddress,
                    kCCKeySizeAES128,
                    &iv,
                    ciphertext,
                    count,
                    outRaw.baseAddress,
                    outRaw.count,
                    &outBytes
                )
            }
        }
        guard status == kCCSuccess, outBytes > 0 else { return nil }
        return outBytes
    }

    private static func readU32BE(_ buf: UnsafeRawBufferPointer, at off: Int) -> UInt32 {
        (UInt32(buf[off]) << 24) | (UInt32(buf[off + 1]) << 16) | (UInt32(buf[off + 2]) << 8) | UInt32(buf[off + 3])
    }
}

/// Zero-steady-state-allocation RS(6,4) GF(2^8) audio FEC reassembler +
/// optional AES-128-CBC decryptor for Moonlight `UDP 48000`.
package final class MoonlightAudioReassembler {
    private static let kData = MoonlightAudioPacket.dataShardsPerGroup
    private static let kParity = MoonlightAudioPacket.parityShardsPerGroup
    private static let slotStride = MoonlightAudioPacket.maxPacketBytes

    private var activeBaseSeq: UInt16 = 0
    private var hasActiveGroup = false
    private var shardSize = 0
    private var dataPresentMask: UInt8 = 0
    private var dataLengths = [Int](repeating: 0, count: kData)
    private var dataSlab = [UInt8](repeating: 0, count: kData * slotStride)
    private var parityPresentMask: UInt8 = 0
    private var paritySlab = [UInt8](repeating: 0, count: kParity * slotStride)
    private var decryptScratch = [UInt8](repeating: 0, count: slotStride + 32)
    private var rsScratch = ReedSolomonScratch()
    private let rikey: Data?
    private let rikeyId: Int32

    package init(encryptionKey: Data? = nil, rikeyId: Int32 = 0) {
        if let encryptionKey, encryptionKey.count == kCCKeySizeAES128 {
            rikey = encryptionKey
        } else {
            rikey = nil
        }
        self.rikeyId = rikeyId
    }

    package func reset() {
        hasActiveGroup = false
        resetGroup(baseSeq: 0)
    }

    /// Ingests one UDP 48000 audio datagram (Opus data PT=97 or RS(6,4) FEC
    /// parity PT=127). Invokes `onOpusFrame` zero-alloc for each decoded or
    /// FEC-recovered 5 ms Opus frame.
    package func ingest(
        _ datagram: UnsafeRawBufferPointer,
        onOpusFrame: (_ sequence: UInt16, _ opusBytes: UnsafeBufferPointer<UInt8>, _ fecRecovered: Bool) -> Void
    ) {
        guard let rtp = MoonlightAudioPacket.parseRtp(datagram), let base = datagram.baseAddress else { return }
        if rtp.payloadType == MoonlightAudioPacket.opusPayloadType {
            let payloadLen = datagram.count - MoonlightAudioPacket.rtpHeaderSize
            guard payloadLen > 0, payloadLen <= Self.slotStride else { return }
            let payloadPtr = base.advanced(by: MoonlightAudioPacket.rtpHeaderSize).assumingMemoryBound(to: UInt8.self)
            let groupBase = rtp.sequence & ~UInt16(Self.kData - 1)
            advanceGroupIfNeeded(baseSeq: groupBase)
            let slot = Int(rtp.sequence &- activeBaseSeq)
            if slot >= 0, slot < Self.kData {
                storeData(slot: slot, ptr: payloadPtr, length: payloadLen)
            }
            emitOpus(sequence: rtp.sequence, ptr: payloadPtr, length: payloadLen, recovered: false, onOpusFrame: onOpusFrame)
            tryRecoverMissing(onOpusFrame: onOpusFrame)
        } else if rtp.payloadType == MoonlightAudioPacket.fecPayloadType {
            guard let fec = MoonlightAudioPacket.parseFecHeader(datagram),
                  fec.shardIndex >= 0, fec.shardIndex < Self.kParity else { return }
            let payloadOffset = MoonlightAudioPacket.rtpHeaderSize + MoonlightAudioPacket.fecHeaderSize
            let payloadLen = datagram.count - payloadOffset
            guard payloadLen > 0, payloadLen <= Self.slotStride else { return }
            advanceGroupIfNeeded(baseSeq: fec.baseSequence)
            guard fec.baseSequence == activeBaseSeq else { return }
            let payloadPtr = base.advanced(by: payloadOffset).assumingMemoryBound(to: UInt8.self)
            storeParity(row: fec.shardIndex, ptr: payloadPtr, length: payloadLen)
            tryRecoverMissing(onOpusFrame: onOpusFrame)
        }
    }

    private func advanceGroupIfNeeded(baseSeq: UInt16) {
        if !hasActiveGroup {
            hasActiveGroup = true
            resetGroup(baseSeq: baseSeq)
            return
        }
        let delta = Int16(bitPattern: baseSeq &- activeBaseSeq)
        if delta > 0 {
            resetGroup(baseSeq: baseSeq)
        }
    }

    private func resetGroup(baseSeq: UInt16) {
        activeBaseSeq = baseSeq
        shardSize = 0
        dataPresentMask = 0
        parityPresentMask = 0
        for idx in 0 ..< Self.kData {
            dataLengths[idx] = 0
        }
    }

    private func storeData(slot: Int, ptr: UnsafePointer<UInt8>, length: Int) {
        shardSize = max(shardSize, length)
        dataSlab.withUnsafeMutableBufferPointer { buf in
            guard let dst = buf.baseAddress else { return }
            let out = dst.advanced(by: slot * Self.slotStride)
            out.update(from: ptr, count: length)
            if length < shardSize {
                out.advanced(by: length).update(repeating: 0, count: shardSize - length)
            }
        }
        dataLengths[slot] = length
        dataPresentMask |= (UInt8(1) << slot)
    }

    private func storeParity(row: Int, ptr: UnsafePointer<UInt8>, length: Int) {
        shardSize = max(shardSize, length)
        paritySlab.withUnsafeMutableBufferPointer { buf in
            guard let dst = buf.baseAddress else { return }
            let out = dst.advanced(by: row * Self.slotStride)
            out.update(from: ptr, count: length)
            if length < shardSize {
                out.advanced(by: length).update(repeating: 0, count: shardSize - length)
            }
        }
        parityPresentMask |= (UInt8(1) << row)
    }

    private func tryRecoverMissing(
        onOpusFrame: (_ sequence: UInt16, _ opusBytes: UnsafeBufferPointer<UInt8>, _ fecRecovered: Bool) -> Void
    ) {
        let missingCount = Self.kData - dataPresentMask.nonzeroBitCount
        let availableParity = parityPresentMask.nonzeroBitCount
        guard missingCount > 0, missingCount <= Self.kParity, availableParity >= missingCount, shardSize > 0 else { return }

        let currentShardSize = shardSize
        populateAudioRsSystem(missingCount: missingCount, shardSize: currentShardSize)
        guard (try? rsScratch.solveInPlace(order: missingCount, shardSize: currentShardSize)) != nil else { return }

        applyRecoveredAudioShards(missingCount: missingCount, shardSize: currentShardSize, onOpusFrame: onOpusFrame)
    }

    private func populateAudioRsSystem(missingCount: Int, shardSize: Int) {
        rsScratch.prepare(order: missingCount, shardSize: shardSize)
        rsScratch.missing.removeAll(keepingCapacity: true)
        for slot in 0 ..< Self.kData where (dataPresentMask & (UInt8(1) << slot)) == 0 {
            rsScratch.missing.append(slot)
        }
        rsScratch.parityRows.removeAll(keepingCapacity: true)
        for row in 0 ..< Self.kParity where (parityPresentMask & (UInt8(1) << row)) != 0 {
            if rsScratch.parityRows.count < missingCount {
                rsScratch.parityRows.append(row)
            }
        }
        for eqIdx in 0 ..< missingCount {
            let row = rsScratch.parityRows[eqIdx]
            fillAudioRhsRow(eqIdx: eqIdx, row: row, shardSize: shardSize)
            for col in 0 ..< missingCount {
                rsScratch.matrix[eqIdx * missingCount + col] = GF256.parityCoefficient(row: row, position: rsScratch.missing[col])
            }
        }
    }

    private func fillAudioRhsRow(eqIdx: Int, row: Int, shardSize: Int) {
        let rhsOff = eqIdx * shardSize
        rsScratch.rhsSlab.withUnsafeMutableBufferPointer { rhsPtr in
            guard let rhsBase = rhsPtr.baseAddress else { return }
            let dst = rhsBase.advanced(by: rhsOff)
            paritySlab.withUnsafeBufferPointer { parPtr in
                if let parBase = parPtr.baseAddress {
                    dst.update(from: parBase.advanced(by: row * Self.slotStride), count: shardSize)
                }
            }
            dataSlab.withUnsafeBufferPointer { dataPtr in
                guard let dataBase = dataPtr.baseAddress else { return }
                for pos in 0 ..< Self.kData where (dataPresentMask & (UInt8(1) << pos)) != 0 {
                    let coeff = GF256.parityCoefficient(row: row, position: pos)
                    GF256.mulAdd(
                        coefficient: coeff,
                        source: dataBase.advanced(by: pos * Self.slotStride),
                        destination: dst,
                        count: shardSize
                    )
                }
            }
        }
    }

    private func applyRecoveredAudioShards(
        missingCount: Int,
        shardSize: Int,
        onOpusFrame: (_ sequence: UInt16, _ opusBytes: UnsafeBufferPointer<UInt8>, _ fecRecovered: Bool) -> Void
    ) {
        for eqIdx in 0 ..< missingCount {
            let slot = rsScratch.missing[eqIdx]
            rsScratch.rhsSlab.withUnsafeBufferPointer { srcPtr in
                guard let srcBase = srcPtr.baseAddress else { return }
                let recoveredPtr = srcBase.advanced(by: eqIdx * shardSize)
                storeData(slot: slot, ptr: recoveredPtr, length: shardSize)
                let seq = activeBaseSeq &+ UInt16(slot)
                emitOpus(sequence: seq, ptr: recoveredPtr, length: shardSize, recovered: true, onOpusFrame: onOpusFrame)
            }
        }
    }

    private func emitOpus(
        sequence: UInt16,
        ptr: UnsafePointer<UInt8>,
        length: Int,
        recovered: Bool,
        onOpusFrame: (_ sequence: UInt16, _ opusBytes: UnsafeBufferPointer<UInt8>, _ fecRecovered: Bool) -> Void
    ) {
        if let rikey {
            guard let plainLen = MoonlightAudioPacket.decryptAesCbc(
                ciphertext: ptr,
                count: length,
                sequence: sequence,
                rikey: rikey,
                rikeyId: rikeyId,
                into: &decryptScratch
            ) else { return }
            decryptScratch.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                onOpusFrame(sequence, UnsafeBufferPointer(start: base, count: plainLen), recovered)
            }
            return
        }
        onOpusFrame(sequence, UnsafeBufferPointer(start: ptr, count: length), recovered)
    }
}
