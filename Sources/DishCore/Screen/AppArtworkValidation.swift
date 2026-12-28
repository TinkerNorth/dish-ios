// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Bounded size (`<= 4 MiB`), magic-byte image validation (PNG/JPEG/WebP only),
/// and strict App Group Top Shelf thumbnail filename validation (`D-104`).
package enum AppArtworkValidation {
    /// Hard 4 MiB ceiling for offline game artwork payloads.
    package static let maxImageBytes = 4 * 1024 * 1024

    /// Validates that `data` is non-empty, `<= 4 MiB`, and starts with a
    /// recognized PNG, JPEG, or WebP magic signature (never SVG/TIFF/PDF/EXR).
    package static func isValidImagePayload(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maxImageBytes else { return false }
        return hasRecognizedImageMagic(data)
    }

    /// True when `data` starts with PNG (`89 50 4E 47 0D 0A 1A 0A`),
    /// JPEG (`FF D8 FF`), or WebP (`RIFF....WEBP`) magic bytes.
    package static func hasRecognizedImageMagic(_ data: Data) -> Bool {
        isPng(data) || isJpeg(data) || isWebP(data)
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

    private static func isPng(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let start = data.startIndex
        return data[start] == 0x89
            && data[start + 1] == 0x50
            && data[start + 2] == 0x4E
            && data[start + 3] == 0x47
            && data[start + 4] == 0x0D
            && data[start + 5] == 0x0A
            && data[start + 6] == 0x1A
            && data[start + 7] == 0x0A
    }

    private static func isJpeg(_ data: Data) -> Bool {
        guard data.count >= 3 else { return false }
        let start = data.startIndex
        return data[start] == 0xFF
            && data[start + 1] == 0xD8
            && data[start + 2] == 0xFF
    }

    private static func isWebP(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let start = data.startIndex
        return data[start] == 0x52
            && data[start + 1] == 0x49
            && data[start + 2] == 0x46
            && data[start + 3] == 0x46
            && data[start + 8] == 0x57
            && data[start + 9] == 0x45
            && data[start + 10] == 0x42
            && data[start + 11] == 0x50
    }
}
