// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// HEVC zero-reorder SPS validation and AV1 OBU Sequence Header parsing helpers.
extension AnnexBParser {

    /// Validates an HEVC SPS RBSP and patches `sps_max_num_reorder_pics` to `0`
    /// when a host encoder omits zero-reorder signaling (cold-path only, runs
    /// strictly when parameter sets change).
    package static func ensureHevcSpsZeroReorder(_ sps: Data) -> Data {
        let rbsp = stripEmulationPrevention(sps)
        guard rbsp.count >= 6 else { return sps }
        var reader = BitstreamReader(rbsp)
        guard let subLayerRange = skipHevcSpsPrefix(&reader) else { return sps }
        var patchedRbsp = rbsp
        var modified = false
        for _ in subLayerRange {
            guard reader.readUE() != nil else { return sps }
            let reorderBitStart = reader.bitPosition
            guard let reorderPics = reader.readUE() else { return sps }
            if reorderPics > 0, reader.bitPosition - reorderBitStart == 1 {
                patchedRbsp[reorderBitStart >> 3] |= UInt8(0x80 >> (reorderBitStart & 7))
                modified = true
            }
            guard reader.readUE() != nil else { return sps }
        }
        return modified ? insertEmulationPrevention(patchedRbsp) : sps
    }

    /// Parses an AV1 OBU Sequence Header (`OBU_SEQUENCE_HEADER = 1`) into a
    /// VideoToolbox-ready `av1C` atom (`4-byte header + raw sequence header OBU`).
    package static func parseAv1SequenceHeader(_ obu: Data) -> Av1ConfigInfo? {
        guard let payloadOffset = av1SequencePayloadOffset(obu) else { return nil }
        let bytes = Array(obu)
        var reader = BitstreamReader(Array(bytes[payloadOffset...]))
        guard let seqProfile = reader.readBits(3) else { return nil }
        reader.skipBits(1)
        guard let reducedStill = reader.readBit() else { return nil }
        let (seqLevelIdx0, seqTier0) = readAv1LevelAndTier(&reader, reducedStill: reducedStill)
        guard let widthBitsMinus1 = reader.readBits(4),
              let heightBitsMinus1 = reader.readBits(4),
              let maxWidthMinus1 = reader.readBits(Int(widthBitsMinus1) + 1),
              let maxHeightMinus1 = reader.readBits(Int(heightBitsMinus1) + 1) else { return nil }

        let highBitDepth: UInt32 = seqProfile >= 1 ? 1 : 0
        var av1C = Data(capacity: 4 + obu.count)
        av1C.append(0x81)
        av1C.append(UInt8(((seqProfile & 0x07) << 5) | (seqLevelIdx0 & 0x1F)))
        av1C.append(UInt8(((seqTier0 & 0x01) << 7) | (highBitDepth << 6)))
        av1C.append(0x00)
        av1C.append(obu)
        return Av1ConfigInfo(
            width: Int32(maxWidthMinus1 + 1),
            height: Int32(maxHeightMinus1 + 1),
            isHdr10: highBitDepth == 1,
            av1CRecord: av1C
        )
    }

    static func inspectAv1Obus(_ raw: UnsafeRawBufferPointer, into scanned: inout ScannedAnnexBFrame) {
        guard !raw.isEmpty else { return }
        scanned.sliceRanges.append(0 ..< raw.count)
        scanned.sampleByteCount = raw.count
        var offset = 0
        while offset < raw.count {
            let header = raw[offset]
            let obuType = (header >> 3) & 0x0F
            let hasExt = (header & 0x04) != 0
            let hasSize = (header & 0x02) != 0
            let start = offset
            offset += hasExt ? 2 : 1
            let payloadSize = hasSize ? readLeb128(raw, offset: &offset) : (raw.count - offset)
            let end = min(offset + payloadSize, raw.count)
            if obuType == 1, end > start {
                scanned.av1SequenceHeader = Data(UnsafeRawBufferPointer(rebasing: raw[start ..< end]))
                scanned.isKeyframe = true
            }
            if end <= offset {
                break
            }
            offset = end
        }
    }

    private static func skipHevcSpsPrefix(_ reader: inout BitstreamReader) -> ClosedRange<Int>? {
        reader.skipBits(20)
        guard let maxSubLayersMinus1 = reader.readBits(3) else { return nil }
        reader.skipBits(1)
        guard skipHevcProfileTierLevel(&reader, maxSubLayersMinus1: Int(maxSubLayersMinus1)),
              reader.readUE() != nil,
              let chromaFormatIdc = reader.readUE() else { return nil }
        if chromaFormatIdc == 3 {
            reader.skipBits(1)
        }
        guard reader.readUE() != nil, reader.readUE() != nil else { return nil }
        if reader.readBit() == 1, !skipFourUE(&reader) {
            return nil
        }
        guard skipThreeUE(&reader), let orderingInfoPresent = reader.readBit() else { return nil }
        let startSubLayer = orderingInfoPresent == 1 ? 0 : Int(maxSubLayersMinus1)
        return startSubLayer ... Int(maxSubLayersMinus1)
    }

    private static func skipThreeUE(_ reader: inout BitstreamReader) -> Bool {
        reader.readUE() != nil && reader.readUE() != nil && reader.readUE() != nil
    }

    private static func skipFourUE(_ reader: inout BitstreamReader) -> Bool {
        skipThreeUE(&reader) && reader.readUE() != nil
    }

    private static func av1SequencePayloadOffset(_ obu: Data) -> Int? {
        guard obu.count >= 6 else { return nil }
        let bytes = Array(obu)
        let headerByte = bytes[0]
        guard ((headerByte >> 3) & 0x0F) == 1 else { return nil }
        let hasExt = (headerByte & 0x04) != 0
        let hasSize = (headerByte & 0x02) != 0
        var offset = hasExt ? 2 : 1
        if hasSize {
            while offset < bytes.count {
                let byte = bytes[offset]
                offset += 1
                if (byte & 0x80) == 0 {
                    break
                }
            }
        }
        return (offset + 3 < bytes.count) ? offset : nil
    }

    private static func readAv1LevelAndTier(_ reader: inout BitstreamReader, reducedStill: UInt32) -> (UInt32, UInt32) {
        if reducedStill == 1 {
            return (reader.readBits(5) ?? 0, 0)
        }
        skipAv1TimingInfo(&reader)
        let initDelayPresent = reader.readBit() ?? 0
        let opPointsMinus1 = Int(reader.readBits(5) ?? 0)
        var level0: UInt32 = 0
        var tier0: UInt32 = 0
        for idx in 0 ... opPointsMinus1 {
            reader.skipBits(12)
            let lvl = reader.readBits(5) ?? 0
            let tier: UInt32 = lvl > 7 ? (reader.readBit() ?? 0) : 0
            if idx == 0 {
                level0 = lvl
                tier0 = tier
            }
            if initDelayPresent == 1, reader.readBit() == 1 {
                reader.skipBits(4)
            }
        }
        return (level0, tier0)
    }

    private static func skipAv1TimingInfo(_ reader: inout BitstreamReader) {
        guard reader.readBit() == 1 else { return }
        reader.skipBits(64)
        if reader.readBit() == 1 {
            reader.skipBits(32)
        }
        if reader.readBit() == 1 {
            reader.skipBits(5)
        }
    }

    private static func readLeb128(_ raw: UnsafeRawBufferPointer, offset: inout Int) -> Int {
        var value = 0
        var shift = 0
        while offset < raw.count, shift < 35 {
            let byte = Int(raw[offset])
            offset += 1
            value |= (byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                break
            }
            shift += 7
        }
        return value
    }

    private static func skipHevcProfileTierLevel(_ reader: inout BitstreamReader, maxSubLayersMinus1: Int) -> Bool {
        reader.skipBits(88)
        guard reader.readBits(8) != nil else { return false }
        guard maxSubLayersMinus1 > 0 else { return true }
        var subProfilePresent: [UInt32] = []
        var subLevelPresent: [UInt32] = []
        for _ in 0 ..< maxSubLayersMinus1 {
            guard let profFlag = reader.readBit(), let lvlFlag = reader.readBit() else { return false }
            subProfilePresent.append(profFlag)
            subLevelPresent.append(lvlFlag)
        }
        if maxSubLayersMinus1 < 8 {
            reader.skipBits((8 - maxSubLayersMinus1) * 2)
        }
        for idx in 0 ..< maxSubLayersMinus1 {
            if subProfilePresent[idx] == 1 {
                reader.skipBits(88)
            }
            if subLevelPresent[idx] == 1 {
                reader.skipBits(8)
            }
        }
        return true
    }
}

private struct BitstreamReader {
    let bytes: [UInt8]
    private(set) var bitPosition = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func skipBits(_ count: Int) {
        bitPosition += count
    }

    mutating func readBit() -> UInt32? {
        let byteIdx = bitPosition >> 3
        guard byteIdx < bytes.count else { return nil }
        let shift = 7 - (bitPosition & 7)
        bitPosition += 1
        return UInt32((bytes[byteIdx] >> shift) & 1)
    }

    mutating func readBits(_ count: Int) -> UInt32? {
        guard count >= 0, count <= 32 else { return nil }
        var out: UInt32 = 0
        for _ in 0 ..< count {
            guard let bit = readBit() else { return nil }
            out = (out << 1) | bit
        }
        return out
    }

    mutating func readUE() -> UInt32? {
        var zeros = 0
        while let bit = readBit(), bit == 0 {
            zeros += 1
            if zeros > 31 {
                return nil
            }
        }
        guard zeros < 32 else { return nil }
        if zeros == 0 {
            return 0
        }
        guard let suffix = readBits(zeros) else { return nil }
        return ((1 << zeros) - 1) + suffix
    }
}
