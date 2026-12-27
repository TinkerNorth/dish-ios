// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Video codec selected by `POST /api/screen` (`stream.video.codec`) or Moonlight RTSP.
package enum ScreenVideoCodec: String, Equatable, Sendable {
    case h264
    case hevc
    case av1
}

/// Extracted parameter sets and 4-byte length-prefixed AVCC/HVCC sample bytes
/// parsed from one Annex B access unit (or OBU frame for AV1).
package struct ParsedAnnexBFrame: Equatable, Sendable {
    package var vps: [Data]
    package var sps: [Data]
    package var pps: [Data]
    package var sampleData: Data
    package var isKeyframe: Bool

    package init(vps: [Data] = [], sps: [Data] = [], pps: [Data] = [], sampleData: Data = Data(), isKeyframe: Bool = false) {
        self.vps = vps
        self.sps = sps
        self.pps = pps
        self.sampleData = sampleData
        self.isKeyframe = isKeyframe
    }
}

/// Zero-slice-copy scan result over one Annex B / AV1 OBU access unit so callers
/// can copy slices directly into a `CMBlockBuffer`.
package struct ScannedAnnexBFrame: Equatable, Sendable {
    package var vps: [Data] = []
    package var sps: [Data] = []
    package var pps: [Data] = []
    package var av1SequenceHeader: Data?
    package var sliceRanges: [Range<Int>] = []
    package var sampleByteCount = 0
    package var isKeyframe = false

    package init() {}

    package mutating func resetKeepingCapacity() {
        if !vps.isEmpty {
            vps.removeAll(keepingCapacity: true)
        }
        if !sps.isEmpty {
            sps.removeAll(keepingCapacity: true)
        }
        if !pps.isEmpty {
            pps.removeAll(keepingCapacity: true)
        }
        av1SequenceHeader = nil
        sliceRanges.removeAll(keepingCapacity: true)
        sampleByteCount = 0
        isKeyframe = false
    }
}

/// Parsed AV1 Sequence Header parameters used to build an ISO/IEC 14496-15 `av1C`
/// configuration atom and CoreMedia color extensions for VideoToolbox `kCMVideoCodecType_AV1`.
package struct Av1ConfigInfo: Equatable, Sendable {
    package let width: Int32
    package let height: Int32
    package let isHdr10: Bool
    package let highBitDepth: Bool
    package let colorPrimaries: UInt8
    package let transferCharacteristics: UInt8
    package let matrixCoefficients: UInt8
    package let av1CRecord: Data

    package init(
        width: Int32,
        height: Int32,
        isHdr10: Bool,
        highBitDepth: Bool = false,
        colorPrimaries: UInt8 = 2,
        transferCharacteristics: UInt8 = 2,
        matrixCoefficients: UInt8 = 2,
        av1CRecord: Data
    ) {
        self.width = width
        self.height = height
        self.isHdr10 = isHdr10
        self.highBitDepth = highBitDepth
        self.colorPrimaries = colorPrimaries
        self.transferCharacteristics = transferCharacteristics
        self.matrixCoefficients = matrixCoefficients
        self.av1CRecord = av1CRecord
    }
}

/// Pure Annex B (`00 00 01` / `00 00 00 01`) NAL & AV1 OBU parser for H.264,
/// HEVC, and AV1. Converts wire Annex B access units into AVCC/HVCC 4-byte
/// big-endian length-prefixed sample buffers, separates VPS/SPS/PPS for
/// `CMVideoFormatDescription`, and validates zero-reorder SPS VUI flags.
package enum AnnexBParser {

    /// Splits an Annex B byte stream into individual raw NAL units (start codes stripped).
    package static func splitNALUnits(_ data: Data) -> [Data] {
        data.withUnsafeBytes { raw in
            var units: [Data] = []
            forEachNALRange(in: raw) { range in
                units.append(Data(UnsafeRawBufferPointer(rebasing: raw[range])))
            }
            return units
        }
    }

    /// Zero-allocation in-place scan over a raw Annex B or AV1 OBU buffer reusing
    /// `scanned`'s preallocated `sliceRanges` storage across steady-state video frames.
    package static func inspect(_ raw: UnsafeRawBufferPointer, codec: ScreenVideoCodec, into scanned: inout ScannedAnnexBFrame) {
        scanned.resetKeepingCapacity()
        if codec == .av1 {
            inspectAv1Obus(raw, into: &scanned)
            return
        }
        forEachNALRange(in: raw) { range in
            guard !range.isEmpty else { return }
            switch codec {
            case .h264:
                classifyH264(range: range, raw: raw, into: &scanned)
            case .hevc:
                classifyHEVC(range: range, raw: raw, into: &scanned)
            case .av1:
                break
            }
        }
    }

    /// Scans an Annex B / AV1 access unit in one pass without copying slice payloads.
    package static func inspect(_ data: Data, codec: ScreenVideoCodec) -> ScannedAnnexBFrame {
        var scanned = ScannedAnnexBFrame()
        data.withUnsafeBytes { raw in
            inspect(raw, codec: codec, into: &scanned)
        }
        return scanned
    }

    /// Parses one Annex B access unit into parameter sets and AVCC/HVCC sample data.
    package static func parse(_ data: Data, codec: ScreenVideoCodec) -> ParsedAnnexBFrame {
        let scanned = inspect(data, codec: codec)
        if codec == .av1 {
            return ParsedAnnexBFrame(sampleData: data, isKeyframe: scanned.isKeyframe)
        }
        var sampleData = Data(count: scanned.sampleByteCount)
        if scanned.sampleByteCount > 0 {
            sampleData.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return }
                writeLengthPrefixedSlices(from: data, ranges: scanned.sliceRanges, into: dstBase)
            }
        }
        return ParsedAnnexBFrame(
            vps: scanned.vps,
            sps: scanned.sps,
            pps: scanned.pps,
            sampleData: sampleData,
            isKeyframe: scanned.isKeyframe
        )
    }

    /// Copies each NAL slice range preceded by its 4-byte big-endian length
    /// directly from a raw Annex B buffer into caller-provided storage with zero
    /// allocations.
    package static func writeLengthPrefixedSlices(
        from raw: UnsafeRawBufferPointer,
        ranges: [Range<Int>],
        into destination: UnsafeMutableRawPointer
    ) {
        guard let srcBase = raw.baseAddress else { return }
        var offset = 0
        var idx = 0
        let total = ranges.count
        while idx < total {
            let range = ranges[idx]
            let count = range.count
            var lengthBE = UInt32(count).bigEndian
            withUnsafeBytes(of: &lengthBE) { lenBytes in
                if let lenBase = lenBytes.baseAddress {
                    destination.advanced(by: offset).copyMemory(from: lenBase, byteCount: 4)
                }
            }
            offset += 4
            destination.advanced(by: offset).copyMemory(from: srcBase.advanced(by: range.lowerBound), byteCount: count)
            offset += count
            idx += 1
        }
    }

    /// Convenience overload reading from `Data`.
    package static func writeLengthPrefixedSlices(
        from data: Data,
        ranges: [Range<Int>],
        into destination: UnsafeMutableRawPointer
    ) {
        data.withUnsafeBytes { raw in
            writeLengthPrefixedSlices(from: raw, ranges: ranges, into: destination)
        }
    }

    /// Removes Annex-B emulation-prevention bytes (`00 00 03` -> `00 00`) from a
    /// raw NAL unit so SPS/VPS bit-level validation reads exact RBSP bits.
    package static func stripEmulationPrevention(_ nal: Data) -> [UInt8] {
        var rbsp: [UInt8] = []
        rbsp.reserveCapacity(nal.count)
        let bytes = Array(nal)
        var i = 0
        while i < bytes.count {
            if i + 2 < bytes.count, bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 3 {
                rbsp.append(0)
                rbsp.append(0)
                i += 3
            } else {
                rbsp.append(bytes[i])
                i += 1
            }
        }
        return rbsp
    }

    /// Inserts Annex-B emulation-prevention bytes (`00 00 00..03` -> `00 00 03 00..03`).
    package static func insertEmulationPrevention(_ rbsp: [UInt8]) -> Data {
        var out = Data()
        out.reserveCapacity(rbsp.count + 8)
        var zeros = 0
        for byte in rbsp {
            if zeros >= 2, byte <= 3 {
                out.append(3)
                zeros = 0
            }
            out.append(byte)
            zeros = byte == 0 ? (zeros + 1) : 0
        }
        return out
    }

    private static func forEachNALRange(in raw: UnsafeRawBufferPointer, body: (Range<Int>) -> Void) {
        let count = raw.count
        var index = 0
        var nalStart: Int?

        while index < count {
            if let codeLen = startCodeLength(raw, at: index) {
                if let start = nalStart, start < index {
                    body(start ..< index)
                }
                index += codeLen
                nalStart = index
            } else {
                index += 1
            }
        }
        if let start = nalStart, start < count {
            body(start ..< count)
        }
    }

    private static func classifyH264(range: Range<Int>, raw: UnsafeRawBufferPointer, into scanned: inout ScannedAnnexBFrame) {
        let nalType = raw[range.lowerBound] & 0x1F
        switch nalType {
        case 7:
            scanned.sps.append(Data(UnsafeRawBufferPointer(rebasing: raw[range])))
        case 8:
            scanned.pps.append(Data(UnsafeRawBufferPointer(rebasing: raw[range])))
        case 9:
            break // Access Unit Delimiter
        default:
            if nalType == 5 {
                scanned.isKeyframe = true
            }
            scanned.sliceRanges.append(range)
            scanned.sampleByteCount += 4 + range.count
        }
    }

    private static func classifyHEVC(range: Range<Int>, raw: UnsafeRawBufferPointer, into scanned: inout ScannedAnnexBFrame) {
        guard range.count >= 2 else { return }
        let nalType = (raw[range.lowerBound] >> 1) & 0x3F
        switch nalType {
        case 32:
            scanned.vps.append(Data(UnsafeRawBufferPointer(rebasing: raw[range])))
        case 33:
            scanned.sps.append(Data(UnsafeRawBufferPointer(rebasing: raw[range])))
        case 34:
            scanned.pps.append(Data(UnsafeRawBufferPointer(rebasing: raw[range])))
        case 35:
            break // Access Unit Delimiter
        default:
            if nalType >= 16, nalType <= 21 {
                scanned.isKeyframe = true
            }
            scanned.sliceRanges.append(range)
            scanned.sampleByteCount += 4 + range.count
        }
    }

    private static func startCodeLength(_ raw: UnsafeRawBufferPointer, at index: Int) -> Int? {
        let count = raw.count
        guard raw[index] == 0 else { return nil }
        if index + 3 < count, raw[index + 1] == 0, raw[index + 2] == 0, raw[index + 3] == 1 {
            return 4
        }
        if index + 2 < count, raw[index + 1] == 0, raw[index + 2] == 1 {
            return 3
        }
        return nil
    }
}
