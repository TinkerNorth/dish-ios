// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Bounded size (`<= 4 MiB`), complete image container validation
/// (PNG, JPEG, WebP, GIF, BMP, ICO — rejecting truncated/malformed payloads
/// and non-raster formats such as SVG/TIFF/PDF/EXR), and strict App Group
/// Top Shelf thumbnail filename validation (`D-104`, `X-13`).
package enum AppArtworkValidation {
    /// Hard 4 MiB ceiling for offline game artwork payloads.
    package static let maxImageBytes = 4 * 1024 * 1024

    /// Validates that `data` is non-empty, `<= 4 MiB`, and contains a
    /// structurally complete PNG, JPEG, WebP, GIF, BMP, or ICO image container.
    package static func isValidImagePayload(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maxImageBytes else { return false }
        return isCompleteImageContainer(data)
    }

    /// True when `data` starts with a recognized PNG, JPEG, WebP, GIF, BMP, or ICO signature.
    package static func hasRecognizedImageMagic(_ data: Data) -> Bool {
        hasPngMagic(data) || hasJpegMagic(data) || hasWebPMagic(data)
            || hasGifMagic(data) || hasBmpMagic(data) || hasIcoMagic(data)
    }

    /// Strict Top Shelf thumbnail filename validation (`^[0-9a-fA-F]{16,64}\.jpg$`).
    package static func isValidTopShelfFilename(_ filename: String) -> Bool {
        guard filename.hasSuffix(".jpg") else { return false }
        let stem = filename.dropLast(4)
        guard stem.count >= 16, stem.count <= 64 else { return false }
        return stem.utf8.allSatisfy { byte in
            (0x30 ... 0x39).contains(byte)
                || (0x41 ... 0x46).contains(byte)
                || (0x61 ... 0x66).contains(byte)
        }
    }

    private static func isCompleteImageContainer(_ data: Data) -> Bool {
        if hasPngMagic(data) {
            return isValidPng(data)
        }
        if hasJpegMagic(data) {
            return isValidJpeg(data)
        }
        if hasWebPMagic(data) {
            return isValidWebP(data)
        }
        if hasGifMagic(data) {
            return isValidGif(data)
        }
        if hasBmpMagic(data) {
            return isValidBmp(data)
        }
        if hasIcoMagic(data) {
            return isValidIco(data)
        }
        return false
    }

    private static func hasPngMagic(_ data: Data) -> Bool {
        matchesBytes(data, at: 0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    private static func hasJpegMagic(_ data: Data) -> Bool {
        matchesBytes(data, at: 0, [0xFF, 0xD8, 0xFF])
    }

    private static func hasWebPMagic(_ data: Data) -> Bool {
        matchesBytes(data, at: 0, [0x52, 0x49, 0x46, 0x46])
            && matchesBytes(data, at: 8, [0x57, 0x45, 0x42, 0x50])
    }

    private static func hasGifMagic(_ data: Data) -> Bool {
        matchesBytes(data, at: 0, [0x47, 0x49, 0x46, 0x38, 0x37, 0x61])
            || matchesBytes(data, at: 0, [0x47, 0x49, 0x46, 0x38, 0x39, 0x61])
    }

    private static func hasBmpMagic(_ data: Data) -> Bool {
        matchesBytes(data, at: 0, [0x42, 0x4D])
    }

    private static func hasIcoMagic(_ data: Data) -> Bool {
        matchesBytes(data, at: 0, [0x00, 0x00, 0x01, 0x00])
    }

    // MARK: - Complete Container Validators

    private static func isValidPng(_ data: Data) -> Bool {
        var offset = 8
        var sawIhdr = false
        var sawIdat = false
        while offset + 12 <= data.count {
            guard let step = readPngChunk(data, at: offset) else { return false }
            if !sawIhdr {
                guard step.isType([0x49, 0x48, 0x44, 0x52]), step.length == 13 else { return false }
                sawIhdr = true
            } else if step.isType([0x49, 0x44, 0x41, 0x54]) {
                sawIdat = true
            } else if step.isType([0x49, 0x45, 0x4E, 0x44]) {
                return step.length == 0 && sawIdat
            }
            offset = step.nextOffset
        }
        return false
    }

    private struct PngChunkStep {
        let data: Data
        let typeOffset: Int
        let length: UInt32
        let nextOffset: Int

        func isType(_ expected: [UInt8]) -> Bool {
            AppArtworkValidation.matchesBytes(data, at: typeOffset, expected)
        }
    }

    private static func readPngChunk(_ data: Data, at offset: Int) -> PngChunkStep? {
        guard let length = readU32BE(data, at: offset) else { return nil }
        let typeOffset = offset + 4
        guard isAsciiAlpha4(data, at: typeOffset) else { return nil }
        let nextOffset = UInt64(offset) + 12 + UInt64(length)
        guard nextOffset <= UInt64(data.count) else { return nil }
        return PngChunkStep(data: data, typeOffset: typeOffset, length: length, nextOffset: Int(nextOffset))
    }

    private static func isValidJpeg(_ data: Data) -> Bool {
        var offset = 2
        var sawSos = false
        while offset < data.count {
            guard let marker = nextJpegMarker(data, offset: &offset) else { return false }
            if marker == 0xD9 {
                return sawSos
            }
            if marker == 0x00 || marker == 0xD8 {
                return false
            }
            if isStandaloneJpegMarker(marker) {
                continue
            }
            guard skipJpegSegment(data, offset: &offset) else { return false }
            if marker == 0xDA {
                sawSos = true
                guard scanJpegEntropy(data, offset: &offset) else { return false }
            }
        }
        return false
    }

    private static func nextJpegMarker(_ data: Data, offset: inout Int) -> UInt8? {
        guard byte(data, at: offset) == 0xFF else { return nil }
        while offset < data.count, byte(data, at: offset) == 0xFF {
            offset += 1
        }
        guard offset < data.count else { return nil }
        let marker = byte(data, at: offset)
        offset += 1
        return marker
    }

    private static func isStandaloneJpegMarker(_ marker: UInt8) -> Bool {
        (0xD0 ... 0xD7).contains(marker) || marker == 0x01
    }

    private static func skipJpegSegment(_ data: Data, offset: inout Int) -> Bool {
        guard let segLen = readU16BE(data, at: offset), segLen >= 2 else { return false }
        let end = UInt64(offset) + UInt64(segLen)
        guard end <= UInt64(data.count) else { return false }
        offset = Int(end)
        return true
    }

    private static func scanJpegEntropy(_ data: Data, offset: inout Int) -> Bool {
        while offset < data.count {
            if byte(data, at: offset) != 0xFF {
                offset += 1
                continue
            }
            let markerStart = offset
            while offset < data.count, byte(data, at: offset) == 0xFF {
                offset += 1
            }
            guard offset < data.count else { return false }
            let next = byte(data, at: offset)
            if next == 0x00 || (0xD0 ... 0xD7).contains(next) {
                offset += 1
                continue
            }
            offset = markerStart
            return true
        }
        return false
    }

    private static func isValidWebP(_ data: Data) -> Bool {
        guard data.count >= 20, let riffSize = readU32LE(data, at: 4) else { return false }
        let total = UInt64(riffSize) + 8
        guard riffSize >= 12, total <= UInt64(data.count) else { return false }
        let validChunk = matchesBytes(data, at: 12, [0x56, 0x50, 0x38, 0x20])
            || matchesBytes(data, at: 12, [0x56, 0x50, 0x38, 0x4C])
            || matchesBytes(data, at: 12, [0x56, 0x50, 0x38, 0x58])
        guard validChunk, let chunkLen = readU32LE(data, at: 16), chunkLen > 0 else { return false }
        return 20 + UInt64(chunkLen) <= total
    }

    private static func isValidGif(_ data: Data) -> Bool {
        guard data.count >= 14 else { return false }
        let packed = byte(data, at: 10)
        var offset = 13
        if (packed & 0x80) != 0 {
            offset += 3 * (1 << (Int(packed & 0x07) + 1))
            guard offset <= data.count else { return false }
        }
        var sawImage = false
        while offset < data.count {
            let introducer = byte(data, at: offset)
            offset += 1
            switch introducer {
            case 0x3B:
                return sawImage
            case 0x2C:
                guard skipGifImageBlock(data, offset: &offset) else { return false }
                sawImage = true
            case 0x21:
                guard offset < data.count else { return false }
                offset += 1
                guard skipGifSubBlocks(data, offset: &offset) else { return false }
            default:
                return false
            }
        }
        return false
    }

    private static func skipGifImageBlock(_ data: Data, offset: inout Int) -> Bool {
        guard offset + 9 <= data.count else { return false }
        let packed = byte(data, at: offset + 8)
        offset += 9
        if (packed & 0x80) != 0 {
            offset += 3 * (1 << (Int(packed & 0x07) + 1))
            guard offset <= data.count else { return false }
        }
        guard offset < data.count else { return false }
        offset += 1
        return skipGifSubBlocks(data, offset: &offset)
    }

    private static func skipGifSubBlocks(_ data: Data, offset: inout Int) -> Bool {
        while offset < data.count {
            let blockLen = Int(byte(data, at: offset))
            offset += 1
            if blockLen == 0 {
                return true
            }
            guard offset + blockLen <= data.count else { return false }
            offset += blockLen
        }
        return false
    }

    private static func isValidBmp(_ data: Data) -> Bool {
        guard data.count >= 26,
              let bfSize = readU32LE(data, at: 2),
              let bfOffBits = readU32LE(data, at: 10),
              let dibSize = readU32LE(data, at: 14) else { return false }
        let minHeader = 14 + UInt64(dibSize)
        return dibSize >= 12
            && UInt64(bfSize) >= minHeader
            && UInt64(bfSize) <= UInt64(data.count)
            && UInt64(bfOffBits) >= minHeader
            && bfOffBits <= bfSize
    }

    private static func isValidIco(_ data: Data) -> Bool {
        guard data.count >= 22, let imageCount = readU16LE(data, at: 4), imageCount >= 1 else { return false }
        let dirEnd = 6 + UInt64(imageCount) * 16
        guard dirEnd <= UInt64(data.count) else { return false }
        for idx in 0 ..< Int(imageCount) {
            let entry = 6 + idx * 16
            guard let bytesInRes = readU32LE(data, at: entry + 8),
                  let imageOffset = readU32LE(data, at: entry + 12),
                  bytesInRes > 0,
                  UInt64(imageOffset) >= dirEnd,
                  UInt64(imageOffset) + UInt64(bytesInRes) <= UInt64(data.count) else { return false }
        }
        return true
    }

    // MARK: - Byte Helpers

    private static func byte(_ data: Data, at offset: Int) -> UInt8 {
        data[data.startIndex + offset]
    }

    private static func matchesBytes(_ data: Data, at offset: Int, _ expected: [UInt8]) -> Bool {
        guard offset + expected.count <= data.count else { return false }
        let base = data.startIndex + offset
        for idx in 0 ..< expected.count where data[base + idx] != expected[idx] {
            return false
        }
        return true
    }

    private static func isAsciiAlpha4(_ data: Data, at offset: Int) -> Bool {
        guard offset + 4 <= data.count else { return false }
        let base = data.startIndex + offset
        for idx in 0 ..< 4 {
            let value = data[base + idx]
            let upper = (0x41 ... 0x5A).contains(value)
            let lower = (0x61 ... 0x7A).contains(value)
            if !upper, !lower {
                return false
            }
        }
        return true
    }

    private static func readU16BE(_ data: Data, at offset: Int) -> UInt16? {
        guard offset + 2 <= data.count else { return nil }
        let base = data.startIndex + offset
        return (UInt16(data[base]) << 8) | UInt16(data[base + 1])
    }

    private static func readU16LE(_ data: Data, at offset: Int) -> UInt16? {
        guard offset + 2 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readU32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    private static func readU32LE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }
}
