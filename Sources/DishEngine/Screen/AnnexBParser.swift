// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Video codec selected by `POST /api/screen` (`stream.codec`).
package enum ScreenVideoCodec: String, Equatable, Sendable {
    case h264
    case h265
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

/// Pure Annex B (`00 00 01` / `00 00 00 01`) NAL parser for H.264 and HEVC.
/// Converts wire Annex B access units into AVCC/HVCC 4-byte big-endian length-
/// prefixed sample buffers and separates VPS/SPS/PPS for `CMVideoFormatDescription`.
package enum AnnexBParser {

    /// Splits an Annex B byte stream into individual raw NAL units (start codes stripped).
    package static func splitNALUnits(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        let count = bytes.count
        var units: [Data] = []
        var index = 0
        var nalStart: Int?

        while index < count {
            if let codeLen = startCodeLength(bytes, at: index) {
                if let start = nalStart, start < index {
                    units.append(Data(bytes[start ..< index]))
                }
                index += codeLen
                nalStart = index
            } else {
                index += 1
            }
        }
        if let start = nalStart, start < count {
            units.append(Data(bytes[start ..< count]))
        }
        return units
    }

    /// Parses one Annex B access unit into parameter sets and AVCC/HVCC sample data.
    package static func parse(_ data: Data, codec: ScreenVideoCodec) -> ParsedAnnexBFrame {
        let units = splitNALUnits(data)
        var parsed = ParsedAnnexBFrame()
        parsed.sampleData.reserveCapacity(data.count + units.count * 4)

        for nal in units where !nal.isEmpty {
            switch codec {
            case .h264:
                classifyH264(nal, into: &parsed)
            case .h265:
                classifyHEVC(nal, into: &parsed)
            }
        }
        return parsed
    }

    private static func classifyH264(_ nal: Data, into parsed: inout ParsedAnnexBFrame) {
        let nalType = nal[nal.startIndex] & 0x1F
        switch nalType {
        case 7: parsed.sps.append(nal)
        case 8: parsed.pps.append(nal)
        case 9: break // Access Unit Delimiter
        default:
            if nalType == 5 {
                parsed.isKeyframe = true
            }
            appendLengthPrefixed(nal, to: &parsed.sampleData)
        }
    }

    private static func classifyHEVC(_ nal: Data, into parsed: inout ParsedAnnexBFrame) {
        guard nal.count >= 2 else { return }
        let nalType = (nal[nal.startIndex] >> 1) & 0x3F
        switch nalType {
        case 32: parsed.vps.append(nal)
        case 33: parsed.sps.append(nal)
        case 34: parsed.pps.append(nal)
        case 35: break // Access Unit Delimiter
        default:
            if nalType >= 16, nalType <= 21 {
                parsed.isKeyframe = true
            }
            appendLengthPrefixed(nal, to: &parsed.sampleData)
        }
    }

    private static func appendLengthPrefixed(_ nal: Data, to output: inout Data) {
        let length = UInt32(nal.count)
        output.append(UInt8((length >> 24) & 0xFF))
        output.append(UInt8((length >> 16) & 0xFF))
        output.append(UInt8((length >> 8) & 0xFF))
        output.append(UInt8(length & 0xFF))
        output.append(nal)
    }

    private static func startCodeLength(_ bytes: [UInt8], at index: Int) -> Int? {
        let count = bytes.count
        if index + 3 < count, bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 0, bytes[index + 3] == 1 {
            return 4
        }
        if index + 2 < count, bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
            return 3
        }
        return nil
    }
}
