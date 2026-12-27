// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Video codec selected by `POST /api/screen` (`stream.video.codec`).
package enum ScreenVideoCodec: String, Equatable, Sendable {
    case h264
    case hevc
}

/// Extracted parameter sets and 4-byte length-prefixed AVCC/HVCC sample bytes
/// parsed from one Annex B access unit.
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

/// Zero-slice-copy scan result over one Annex B access unit so callers can
/// copy length-prefixed slices directly into a `CMBlockBuffer`.
package struct ScannedAnnexBFrame: Equatable, Sendable {
    package var vps: [Data] = []
    package var sps: [Data] = []
    package var pps: [Data] = []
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
        sliceRanges.removeAll(keepingCapacity: true)
        sampleByteCount = 0
        isKeyframe = false
    }
}

/// Pure Annex B (`00 00 01` / `00 00 00 01`) NAL parser for H.264 and HEVC.
/// Converts wire Annex B access units into AVCC/HVCC 4-byte big-endian length-
/// prefixed sample buffers and separates VPS/SPS/PPS for `CMVideoFormatDescription`.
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

    /// Zero-allocation in-place scan over a raw Annex B buffer reusing `scanned`'s
    /// preallocated `sliceRanges` storage across steady-state video frames.
    package static func inspect(_ raw: UnsafeRawBufferPointer, codec: ScreenVideoCodec, into scanned: inout ScannedAnnexBFrame) {
        scanned.resetKeepingCapacity()
        forEachNALRange(in: raw) { range in
            guard !range.isEmpty else { return }
            switch codec {
            case .h264:
                classifyH264(range: range, raw: raw, into: &scanned)
            case .hevc:
                classifyHEVC(range: range, raw: raw, into: &scanned)
            }
        }
    }

    /// Scans an Annex B access unit in one pass without copying slice payloads.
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
