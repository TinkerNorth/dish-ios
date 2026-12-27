// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CommonCrypto
import Foundation

/// Clean-room Moonlight RTP audio packet parser, systematic Vandermonde RS(6,4)
/// GF(2^8) FEC reassembler, and optional AES-128-CBC (`SS_ENC_AUDIO`) decryptor
/// for `UDP 48000` 5 ms Opus packets (2.0 / 5.1 / 7.1, LGPL-3.0-or-later).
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

    /// Decrypts optional `SS_ENC_AUDIO` AES-128-CBC ciphertext into `output`
    /// using a stack-allocated 16-byte IV (zero heap allocation per 5 ms packet).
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
        let ivBlock = AudioCbcIv16(firstWordBigEndian: ivWord.bigEndian)
        var outBytes = 0
        let status: CCCryptorStatus = withUnsafeBytes(of: ivBlock) { ivRaw in
            rikey.withUnsafeBytes { keyRaw in
                output.withUnsafeMutableBytes { outRaw in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES128),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyRaw.baseAddress,
                        kCCKeySizeAES128,
                        ivRaw.baseAddress,
                        ciphertext,
                        count,
                        outRaw.baseAddress,
                        outRaw.count,
                        &outBytes
                    )
                }
            }
        }
        guard status == kCCSuccess, outBytes > 0 else { return nil }
        return outBytes
    }

    private struct AudioCbcIv16 {
        let w0: UInt32
        let w1: UInt32 = 0
        let w2: UInt32 = 0
        let w3: UInt32 = 0

        init(firstWordBigEndian: UInt32) {
            w0 = firstWordBigEndian
        }
    }

    private static func readU32BE(_ buf: UnsafeRawBufferPointer, at off: Int) -> UInt32 {
        (UInt32(buf[off]) << 24) | (UInt32(buf[off + 1]) << 16) | (UInt32(buf[off + 2]) << 8) | UInt32(buf[off + 3])
    }
}

/// Zero-steady-state-allocation systematic Vandermonde RS(6,4) GF(2^8) audio
/// FEC reassembler + optional AES-128-CBC decryptor for Moonlight `UDP 48000`.
/// Anchors FEC blocks dynamically to `fec.baseSequence` with an 8-slot modular
/// `UInt16` packet ring so arbitrary initial RTP sequences (`% 4 != 0`) and
/// `65535 -> 0` wraparound recover cleanly without assuming alignment.
package final class MoonlightAudioReassembler {
    private static let kData = MoonlightAudioPacket.dataShardsPerGroup
    private static let kParity = MoonlightAudioPacket.parityShardsPerGroup
    private static let slotStride = MoonlightAudioPacket.maxPacketBytes
    private static let ringSlots = 8
    private static let vandermondeParity = GF256.vandermondeParityMatrix(dataShards: kData, parityShards: kParity)

    private var activeBaseSeq: UInt16 = 0
    private var hasActiveGroup = false
    private var shardSize = 0
    private var dataPresentMask: UInt8 = 0
    private var dataLengths = [Int](repeating: 0, count: kData)
    private var dataSlab = [UInt8](repeating: 0, count: kData * slotStride)
    private var parityPresentMask: UInt8 = 0
    private var parityLengths = [Int](repeating: 0, count: kParity)
    private var paritySlab = [UInt8](repeating: 0, count: kParity * slotStride)

    private var ringValid = [Bool](repeating: false, count: ringSlots)
    private var ringSeq = [UInt16](repeating: 0, count: ringSlots)
    private var ringLengths = [Int](repeating: 0, count: ringSlots)
    private var ringSlab = [UInt8](repeating: 0, count: ringSlots * slotStride)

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
        for idx in 0 ..< Self.ringSlots {
            ringValid[idx] = false
        }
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
            storeInRing(sequence: rtp.sequence, ptr: payloadPtr, length: payloadLen)
            if hasActiveGroup {
                let offset = Int(Int16(bitPattern: rtp.sequence &- activeBaseSeq))
                if offset >= 0, offset < Self.kData, (dataPresentMask & (UInt8(1) << offset)) == 0 {
                    storeData(slot: offset, ptr: payloadPtr, length: payloadLen)
                }
            }
            emitOpus(sequence: rtp.sequence, ptr: payloadPtr, length: payloadLen, recovered: false, onOpusFrame: onOpusFrame)
            tryRecoverMissing(onOpusFrame: onOpusFrame)
        } else if rtp.payloadType == MoonlightAudioPacket.fecPayloadType {
            guard let fec = MoonlightAudioPacket.parseFecHeader(datagram),
                  fec.shardIndex >= 0, fec.shardIndex < Self.kParity else { return }
            let payloadOffset = MoonlightAudioPacket.rtpHeaderSize + MoonlightAudioPacket.fecHeaderSize
            let payloadLen = datagram.count - payloadOffset
            guard payloadLen > 0, payloadLen <= Self.slotStride else { return }
            anchorGroup(baseSeq: fec.baseSequence)
            guard fec.baseSequence == activeBaseSeq else { return }
            let payloadPtr = base.advanced(by: payloadOffset).assumingMemoryBound(to: UInt8.self)
            storeParity(row: fec.shardIndex, ptr: payloadPtr, length: payloadLen)
            tryRecoverMissing(onOpusFrame: onOpusFrame)
        }
    }

    private func storeInRing(sequence: UInt16, ptr: UnsafePointer<UInt8>, length: Int) {
        let slot = Int(sequence) & (Self.ringSlots - 1)
        ringSlab.withUnsafeMutableBufferPointer { buf in
            guard let dst = buf.baseAddress else { return }
            dst.advanced(by: slot * Self.slotStride).update(from: ptr, count: length)
        }
        ringSeq[slot] = sequence
        ringLengths[slot] = length
        ringValid[slot] = true
    }

    private func anchorGroup(baseSeq: UInt16) {
        if !hasActiveGroup {
            hasActiveGroup = true
            resetGroup(baseSeq: baseSeq)
            backfillGroupFromRing(baseSeq: baseSeq)
            return
        }
        let delta = Int16(bitPattern: baseSeq &- activeBaseSeq)
        if delta > 0 {
            resetGroup(baseSeq: baseSeq)
            backfillGroupFromRing(baseSeq: baseSeq)
        }
    }

    private func backfillGroupFromRing(baseSeq: UInt16) {
        for slot in 0 ..< Self.kData {
            let expectedSeq = baseSeq &+ UInt16(slot)
            let ringIdx = Int(expectedSeq) & (Self.ringSlots - 1)
            guard ringValid[ringIdx], ringSeq[ringIdx] == expectedSeq else { continue }
            let len = ringLengths[ringIdx]
            ringSlab.withUnsafeBufferPointer { ringBuf in
                guard let base = ringBuf.baseAddress else { return }
                storeData(slot: slot, ptr: base.advanced(by: ringIdx * Self.slotStride), length: len)
            }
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
        for idx in 0 ..< Self.kParity {
            parityLengths[idx] = 0
        }
    }

    private func growShardSizeIfNeeded(to newLength: Int) {
        guard newLength > shardSize else { return }
        shardSize = newLength
        dataSlab.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for slot in 0 ..< Self.kData where (dataPresentMask & (UInt8(1) << slot)) != 0 {
                let existing = dataLengths[slot]
                if existing < newLength {
                    base.advanced(by: slot * Self.slotStride + existing).update(repeating: 0, count: newLength - existing)
                }
            }
        }
        paritySlab.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for row in 0 ..< Self.kParity where (parityPresentMask & (UInt8(1) << row)) != 0 {
                let existing = parityLengths[row]
                if existing < newLength {
                    base.advanced(by: row * Self.slotStride + existing).update(repeating: 0, count: newLength - existing)
                }
            }
        }
    }

    private func storeData(slot: Int, ptr: UnsafePointer<UInt8>, length: Int) {
        growShardSizeIfNeeded(to: length)
        let targetSize = shardSize
        dataSlab.withUnsafeMutableBufferPointer { buf in
            guard let dst = buf.baseAddress else { return }
            let out = dst.advanced(by: slot * Self.slotStride)
            out.update(from: ptr, count: length)
            if length < targetSize {
                out.advanced(by: length).update(repeating: 0, count: targetSize - length)
            }
        }
        dataLengths[slot] = length
        dataPresentMask |= (UInt8(1) << slot)
    }

    private func storeParity(row: Int, ptr: UnsafePointer<UInt8>, length: Int) {
        guard (parityPresentMask & (UInt8(1) << row)) == 0 else { return }
        growShardSizeIfNeeded(to: length)
        let targetSize = shardSize
        paritySlab.withUnsafeMutableBufferPointer { buf in
            guard let dst = buf.baseAddress else { return }
            let out = dst.advanced(by: row * Self.slotStride)
            out.update(from: ptr, count: length)
            if length < targetSize {
                out.advanced(by: length).update(repeating: 0, count: targetSize - length)
            }
        }
        parityLengths[row] = length
        parityPresentMask |= (UInt8(1) << row)
    }

    private func tryRecoverMissing(
        onOpusFrame: (_ sequence: UInt16, _ opusBytes: UnsafeBufferPointer<UInt8>, _ fecRecovered: Bool) -> Void
    ) {
        guard hasActiveGroup else { return }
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
                rsScratch.matrix[eqIdx * missingCount + col] = Self.vandermondeParity[row * Self.kData + rsScratch.missing[col]]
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
                    let coeff = Self.vandermondeParity[row * Self.kData + pos]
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
                storeInRing(sequence: seq, ptr: recoveredPtr, length: shardSize)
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
