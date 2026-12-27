// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// HEVC zero-reorder SPS bit-level patching and full AV1 OBU Sequence Header
/// (`timing_info`, `decoder_model_info`, `color_config`) parsing helpers.
extension AnnexBParser {

    /// Validates an HEVC SPS RBSP and rewrites any non-zero
    /// `sps_max_num_reorder_pics[i]` to `ue(0)` (`1`) at the bit level while
    /// preserving every remaining RBSP bit and re-inserting emulation prevention
    /// bytes (cold-path only, runs strictly when parameter sets change).
    package static func ensureHevcSpsZeroReorder(_ sps: Data) -> Data {
        let rbsp = stripEmulationPrevention(sps)
        guard rbsp.count >= 6, let rbspStopBit = findRbspStopBit(in: rbsp) else { return sps }
        var reader = BitstreamReader(rbsp)
        guard let subLayerRange = skipHevcSpsPrefix(&reader) else { return sps }

        var patches: [Range<Int>] = []
        for _ in subLayerRange {
            guard reader.readUE() != nil else { return sps }
            let reorderStart = reader.bitPosition
            guard let reorderPics = reader.readUE() else { return sps }
            let reorderEnd = reader.bitPosition
            if reorderPics > 0 {
                patches.append(reorderStart ..< reorderEnd)
            }
            guard reader.readUE() != nil else { return sps }
        }
        guard !patches.isEmpty else { return sps }

        var writer = BitstreamWriter()
        var cursor = 0
        for patch in patches {
            writer.copyBits(from: rbsp, range: cursor ..< patch.lowerBound)
            writer.writeUE(0)
            cursor = patch.upperBound
        }
        guard cursor <= rbspStopBit else { return sps }
        writer.copyBits(from: rbsp, range: cursor ..< rbspStopBit)
        return insertEmulationPrevention(writer.finishRbsp())
    }

    /// Parses an AV1 OBU Sequence Header (`OBU_SEQUENCE_HEADER = 1`) including
    /// `timing_info` (`uvlc()`), `decoder_model_info`, `frame_id_numbers_present`,
    /// and `color_config()` into a VideoToolbox-ready `av1C` atom and CoreMedia
    /// color metadata (supporting Profile 0 10-bit 4:2:0 HDR10).
    package static func parseAv1SequenceHeader(_ obu: Data) -> Av1ConfigInfo? {
        guard let payloadOffset = av1SequencePayloadOffset(obu) else { return nil }
        let bytes = Array(obu)
        var reader = BitstreamReader(Array(bytes[payloadOffset...]))
        guard let seqProfile = reader.readBits(3) else { return nil }
        reader.skipBits(1) // still_picture
        guard let reducedStill = reader.readBit(),
              let opInfo = readAv1OperatingPoints(&reader, reducedStill: reducedStill),
              let dims = readAv1FrameDimensions(&reader),
              skipAv1SequenceTools(&reader, reducedStill: reducedStill),
              let color = readAv1ColorConfig(&reader, seqProfile: seqProfile) else { return nil }

        let byte2 = UInt8(
            ((opInfo.tier0 & 0x01) << 7)
                | ((color.highBitDepth & 0x01) << 6)
                | ((color.twelveBit & 0x01) << 5)
                | ((color.monoChrome & 0x01) << 4)
                | ((color.subsamplingX & 0x01) << 3)
                | ((color.subsamplingY & 0x01) << 2)
                | (color.chromaSamplePos & 0x03)
        )
        var av1C = Data(capacity: 4 + obu.count)
        av1C.append(0x81)
        av1C.append(UInt8(((seqProfile & 0x07) << 5) | (opInfo.level0 & 0x1F)))
        av1C.append(byte2)
        av1C.append(0x00)
        av1C.append(obu)

        let isHdr10 = color.highBitDepth == 1
            && (color.transferCharacteristics == 16 || color.colorPrimaries == 9)
        return Av1ConfigInfo(
            width: dims.width,
            height: dims.height,
            isHdr10: isHdr10,
            highBitDepth: color.highBitDepth == 1,
            colorPrimaries: color.colorPrimaries,
            transferCharacteristics: color.transferCharacteristics,
            matrixCoefficients: color.matrixCoefficients,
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

    static func findRbspStopBit(in rbsp: [UInt8]) -> Int? {
        var byteIdx = rbsp.count - 1
        while byteIdx >= 0 {
            let byte = rbsp[byteIdx]
            if byte != 0 {
                let trailingZeros = byte.trailingZeroBitCount
                return byteIdx * 8 + (7 - trailingZeros)
            }
            byteIdx -= 1
        }
        return nil
    }

    private struct Av1OperatingPointInfo {
        let level0: UInt32
        let tier0: UInt32
    }

    private struct Av1ColorInfo {
        let highBitDepth: UInt32
        let twelveBit: UInt32
        let monoChrome: UInt32
        let colorPrimaries: UInt8
        let transferCharacteristics: UInt8
        let matrixCoefficients: UInt8
        let subsamplingX: UInt32
        let subsamplingY: UInt32
        let chromaSamplePos: UInt32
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

    private static func readAv1OperatingPoints(_ reader: inout BitstreamReader, reducedStill: UInt32) -> Av1OperatingPointInfo? {
        if reducedStill == 1 {
            guard let lvl = reader.readBits(5) else { return nil }
            return Av1OperatingPointInfo(level0: lvl, tier0: 0)
        }
        guard let (hasDecoderModel, bufDelayLen) = skipAv1TimingAndDecoderModel(&reader),
              let initDelayPresent = reader.readBit(),
              let opPointsMinus1 = reader.readBits(5) else { return nil }
        var result = Av1OperatingPointInfo(level0: 0, tier0: 0)
        for idx in 0 ... Int(opPointsMinus1) {
            guard let point = readSingleAv1OperatingPoint(
                &reader,
                hasDecoderModel: hasDecoderModel,
                bufDelayLen: bufDelayLen,
                initDelayPresent: initDelayPresent == 1
            ) else { return nil }
            if idx == 0 {
                result = point
            }
        }
        return result
    }

    private static func readSingleAv1OperatingPoint(
        _ reader: inout BitstreamReader,
        hasDecoderModel: Bool,
        bufDelayLen: Int,
        initDelayPresent: Bool
    ) -> Av1OperatingPointInfo? {
        guard reader.readBits(12) != nil, let lvl = reader.readBits(5) else { return nil }
        let tier: UInt32
        if lvl > 7 {
            guard let readTier = reader.readBit() else { return nil }
            tier = readTier
        } else {
            tier = 0
        }
        if hasDecoderModel {
            guard let presentForOp = reader.readBit() else { return nil }
            if presentForOp == 1 {
                reader.skipBits(2 * bufDelayLen + 1)
            }
        }
        if initDelayPresent {
            guard let initForOp = reader.readBit() else { return nil }
            if initForOp == 1 {
                reader.skipBits(4)
            }
        }
        return Av1OperatingPointInfo(level0: lvl, tier0: tier)
    }

    private static func skipAv1TimingAndDecoderModel(_ reader: inout BitstreamReader) -> (Bool, Int)? {
        guard let timingPresent = reader.readBit() else { return nil }
        guard timingPresent == 1 else { return (false, 0) }
        reader.skipBits(64) // num_units_in_display_tick (32) + time_scale (32)
        guard let equalInterval = reader.readBit() else { return nil }
        if equalInterval == 1, reader.readAv1Uvlc() == nil {
            return nil
        }
        guard let decoderModelPresent = reader.readBit() else { return nil }
        guard decoderModelPresent == 1 else { return (false, 0) }
        guard let bufDelayMinus1 = reader.readBits(5) else { return nil }
        reader.skipBits(42) // num_units_in_decoding_tick (32) + buf_rem (5) + frame_pres (5)
        return (true, Int(bufDelayMinus1) + 1)
    }

    private static func readAv1FrameDimensions(_ reader: inout BitstreamReader) -> (width: Int32, height: Int32)? {
        guard let widthBitsMinus1 = reader.readBits(4),
              let heightBitsMinus1 = reader.readBits(4),
              let maxWidthMinus1 = reader.readBits(Int(widthBitsMinus1) + 1),
              let maxHeightMinus1 = reader.readBits(Int(heightBitsMinus1) + 1) else { return nil }
        return (Int32(maxWidthMinus1 + 1), Int32(maxHeightMinus1 + 1))
    }

    private static func skipAv1SequenceTools(_ reader: inout BitstreamReader, reducedStill: UInt32) -> Bool {
        if reducedStill == 0 {
            guard let frameIdPresent = reader.readBit() else { return false }
            if frameIdPresent == 1 {
                reader.skipBits(7)
            }
        }
        reader.skipBits(3) // use_128x128_superblock + enable_filter_intra + enable_intra_edge_filter
        if reducedStill == 0, !skipAv1OrderAndScreenTools(&reader) {
            return false
        }
        reader.skipBits(3) // enable_superres + enable_cdef + enable_restoration
        return reader.bitPosition <= reader.totalBits
    }

    private static func skipAv1OrderAndScreenTools(_ reader: inout BitstreamReader) -> Bool {
        reader.skipBits(4) // interintra + masked + warped + dual_filter
        guard let enableOrderHint = reader.readBit() else { return false }
        if enableOrderHint == 1 {
            reader.skipBits(2) // enable_jnt_comp + enable_ref_frame_mvs
        }
        guard let chooseScreenTools = reader.readBit() else { return false }
        let forceScreenTools: UInt32
        if chooseScreenTools == 1 {
            forceScreenTools = 2
        } else {
            guard let force = reader.readBit() else { return false }
            forceScreenTools = force
        }
        if forceScreenTools > 0 {
            guard let chooseIntMv = reader.readBit() else { return false }
            if chooseIntMv == 0 {
                reader.skipBits(1)
            }
        }
        if enableOrderHint == 1 {
            reader.skipBits(3) // order_hint_bits_minus_1
        }
        return true
    }

    private static func readAv1ColorConfig(_ reader: inout BitstreamReader, seqProfile: UInt32) -> Av1ColorInfo? {
        guard let highBitDepth = reader.readBit() else { return nil }
        let twelveBit: UInt32 = (seqProfile == 2 && highBitDepth == 1) ? (reader.readBit() ?? 2) : 0
        guard twelveBit <= 1 else { return nil }
        let monoChrome: UInt32 = seqProfile == 1 ? 0 : (reader.readBit() ?? 2)
        guard monoChrome <= 1, let (primaries, transfer, matrix) = readAv1ColorPrimaries(&reader) else { return nil }
        let (subX, subY, chromaPos) = readAv1Subsampling(
            &reader,
            seqProfile: seqProfile,
            twelveBit: twelveBit,
            monoChrome: monoChrome,
            isSrgb: primaries == 1 && transfer == 13 && matrix == 0
        )
        return Av1ColorInfo(
            highBitDepth: highBitDepth,
            twelveBit: twelveBit,
            monoChrome: monoChrome,
            colorPrimaries: primaries,
            transferCharacteristics: transfer,
            matrixCoefficients: matrix,
            subsamplingX: subX,
            subsamplingY: subY,
            chromaSamplePos: chromaPos
        )
    }

    private static func readAv1ColorPrimaries(_ reader: inout BitstreamReader) -> (UInt8, UInt8, UInt8)? {
        guard let descPresent = reader.readBit() else { return nil }
        guard descPresent == 1 else { return (2, 2, 2) }
        guard let primaries = reader.readBits(8),
              let transfer = reader.readBits(8),
              let matrix = reader.readBits(8) else { return nil }
        return (UInt8(primaries), UInt8(transfer), UInt8(matrix))
    }

    private static func readAv1Subsampling(
        _ reader: inout BitstreamReader,
        seqProfile: UInt32,
        twelveBit: UInt32,
        monoChrome: UInt32,
        isSrgb: Bool
    ) -> (UInt32, UInt32, UInt32) {
        if monoChrome == 1 {
            reader.skipBits(1) // color_range
            return (1, 1, 0)
        }
        if isSrgb {
            return (0, 0, 0)
        }
        reader.skipBits(1) // color_range
        let subX: UInt32
        let subY: UInt32
        if seqProfile == 0 {
            subX = 1
            subY = 1
        } else if seqProfile == 1 {
            subX = 0
            subY = 0
        } else if twelveBit == 1 {
            subX = reader.readBit() ?? 1
            subY = subX == 1 ? (reader.readBit() ?? 0) : 0
        } else {
            subX = 1
            subY = 0
        }
        let chromaPos: UInt32 = (subX == 1 && subY == 1) ? (reader.readBits(2) ?? 0) : 0
        return (subX, subY, chromaPos)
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
