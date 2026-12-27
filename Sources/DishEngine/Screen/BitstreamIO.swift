// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Bit-level reader supporting ITU-T H.264/HEVC Exp-Golomb (`ue(v)`/`se(v)`)
/// and AV1 `uvlc()` decoding for cold-path parameter set / sequence header parsing.
struct BitstreamReader {
    let bytes: [UInt8]
    private(set) var bitPosition = 0

    var totalBits: Int {
        bytes.count * 8
    }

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

    mutating func readSE() -> Int32? {
        guard let code = readUE() else { return nil }
        let magnitude = Int32((code + 1) >> 1)
        return (code & 1) != 0 ? magnitude : -magnitude
    }

    mutating func readAv1Uvlc() -> UInt32? {
        var zeros = 0
        while let bit = readBit(), bit == 0 {
            zeros += 1
            if zeros >= 32 {
                return UInt32.max
            }
        }
        if zeros == 0 {
            return 0
        }
        guard let val = readBits(zeros) else { return nil }
        return val + (UInt32(1) << zeros) - 1
    }
}

/// Bit-level writer for splicing RBSP fields (`ue(v)`, fixed-width bits, raw
/// bit-range copies) and terminating with `rbsp_trailing_bits()`.
struct BitstreamWriter {
    private var bytes: [UInt8] = []
    private var currentByte: UInt8 = 0
    private var bitCount = 0

    mutating func writeBit(_ bit: UInt32) {
        currentByte = (currentByte << 1) | UInt8(bit & 1)
        bitCount += 1
        if bitCount == 8 {
            bytes.append(currentByte)
            currentByte = 0
            bitCount = 0
        }
    }

    mutating func writeBits(_ value: UInt32, count: Int) {
        guard count > 0 else { return }
        for shift in stride(from: count - 1, through: 0, by: -1) {
            writeBit((value >> shift) & 1)
        }
    }

    mutating func writeUE(_ value: UInt32) {
        let codeNum = UInt64(value) + 1
        let bitLen = 64 - codeNum.leadingZeroBitCount
        let zeros = bitLen - 1
        for _ in 0 ..< zeros {
            writeBit(0)
        }
        writeBits(UInt32(codeNum), count: bitLen)
    }

    mutating func copyBits(from source: [UInt8], range: Range<Int>) {
        var pos = range.lowerBound
        while pos < range.upperBound {
            let byteIdx = pos >> 3
            guard byteIdx < source.count else { break }
            let bit = UInt32((source[byteIdx] >> (7 - (pos & 7))) & 1)
            writeBit(bit)
            pos += 1
        }
    }

    /// Appends the ITU-T H.264/HEVC `rbsp_trailing_bits()` stop `1` bit and
    /// zero-pads to the next byte boundary.
    mutating func finishRbsp() -> [UInt8] {
        writeBit(1)
        if bitCount > 0 {
            currentByte <<= (8 - bitCount)
            bytes.append(currentByte)
            currentByte = 0
            bitCount = 0
        }
        return bytes
    }
}
