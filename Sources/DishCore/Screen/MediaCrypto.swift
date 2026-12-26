// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Foundation

/// Media-lane key direction byte (`satellite/docs/contract.md`, "Keys").
package enum MediaDirection: UInt8, Sendable, Equatable {
    case up = 0x00
    case down = 0x01
}

/// Media-lane AEAD cipher (`satellite/docs/contract.md`, "Datagram").
package enum MediaAead: String, Sendable, Equatable, CaseIterable {
    case aes256Gcm = "aes256gcm"
    case chacha20Poly1305 = "chacha20poly1305"
}

/// Pre-AEAD validation errors on the media lane.
package enum MediaCryptoError: Error, Equatable {
    case malformedDatagram
    case invalidKeyLength
    case invalidSaltLength
    case bufferTooSmall
}

/// Cleartext 12-byte media datagram header (`streamId(4 BE) | packetNumber(8 BE)`).
package struct MediaDatagramHeader: Equatable, Sendable {
    package let streamId: UInt32
    package let packetNumber: UInt64

    @inlinable
    package init(streamId: UInt32, packetNumber: UInt64) {
        self.streamId = streamId
        self.packetNumber = packetNumber
    }
}

/// Protocol 6 media-lane key derivation, viewer tag and AEAD framing
/// (`satellite/docs/contract.md`, "Keys" and "Datagram").
package enum MediaCrypto {
    package static let clearHeaderBytes = 12
    package static let authTagBytes = 16
    package static let nonceBytes = 12
    package static let saltBytes = 16
    package static let viewerTagBytes = 8
    package static let defaultDatagramBytes = 1200
    package static let maxDatagramBytes = 1472

    private static let mediaInfoLabel = Data("satellite-media-v1".utf8)
    private static let viewerTagLabel = Data("satellite-viewer-tag".utf8)

    /// `HKDF-SHA256(ikm = pairingKey, salt = streamSalt || viewerSalt,
    /// info = "satellite-media-v1" || dir(1) || streamId(4 BE))` (32 bytes).
    package static func deriveMediaKey(
        pairingKey: Data,
        streamSalt: Data,
        viewerSalt: Data,
        streamId: UInt32,
        direction: MediaDirection
    ) -> SymmetricKey {
        var salt = Data(capacity: streamSalt.count + viewerSalt.count)
        salt.append(streamSalt)
        salt.append(viewerSalt)
        var info = Data(capacity: mediaInfoLabel.count + 5)
        info.append(mediaInfoLabel)
        info.append(direction.rawValue)
        info.append(contentsOf: SessionCrypto.bigEndianBytes(streamId))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: pairingKey),
            salt: salt,
            info: info,
            outputByteCount: ProtocolConstants.cryptoKeySize
        )
    }

    /// First 8 bytes of `SHA-256("satellite-viewer-tag" || viewerSalt)`.
    package static func viewerTag(viewerSalt: Data) -> Data {
        var input = Data(capacity: viewerTagLabel.count + viewerSalt.count)
        input.append(viewerTagLabel)
        input.append(viewerSalt)
        return Data(SHA256.hash(data: input).prefix(viewerTagBytes))
    }

    /// Lowercase 16-character hex encoding of `viewerTag(viewerSalt:)`.
    package static func viewerTagHex(viewerSalt: Data) -> String {
        hexEncodeLower(viewerTag(viewerSalt: viewerSalt))
    }

    /// Cleartext header of one media datagram read in place; nil if shorter than
    /// the 12-byte header plus 16-byte AEAD tag.
    @inlinable
    package static func parseHeader(_ datagram: UnsafeRawBufferPointer) -> MediaDatagramHeader? {
        guard datagram.count >= clearHeaderBytes + authTagBytes else { return nil }
        return MediaDatagramHeader(
            streamId: loadU32BE(datagram, at: 0),
            packetNumber: loadU64BE(datagram, at: 4)
        )
    }

    /// Seal one media datagram (`streamId | packetNumber | ciphertext | tag`).
    package static func seal(
        aead: MediaAead,
        key: SymmetricKey,
        streamId: UInt32,
        packetNumber: UInt64,
        plaintext: Data
    ) throws -> Data {
        let total = clearHeaderBytes + plaintext.count + authTagBytes
        var out = Data(count: total)
        let written = try out.withUnsafeMutableBytes { dst in
            try plaintext.withUnsafeBytes { src in
                try seal(
                    aead: aead,
                    key: key,
                    streamId: streamId,
                    packetNumber: packetNumber,
                    plaintext: src,
                    into: dst
                )
            }
        }
        return written == total ? out : Data(out.prefix(written))
    }

    /// Zero-header-allocation seal into caller-supplied storage (`header + ciphertext + tag`).
    @inlinable
    package static func seal(
        aead: MediaAead,
        key: SymmetricKey,
        streamId: UInt32,
        packetNumber: UInt64,
        plaintext: UnsafeRawBufferPointer,
        into datagram: UnsafeMutableRawBufferPointer
    ) throws -> Int {
        let needed = clearHeaderBytes + plaintext.count + authTagBytes
        guard datagram.count >= needed else { throw MediaCryptoError.bufferTooSmall }
        writeHeader(streamId: streamId, packetNumber: packetNumber, into: datagram)
        let aad = UnsafeRawBufferPointer(rebasing: datagram[..<clearHeaderBytes])
        var nonce = mediaNonceWords(packetNumber: packetNumber)
        let box = UnsafeMutableRawBufferPointer(rebasing: datagram[clearHeaderBytes...])
        let written = try withUnsafeBytes(of: &nonce) { nonceBytes in
            try sealBody(aead: aead, key: key, nonce: nonceBytes, aad: aad, plaintext: plaintext, into: box)
        }
        return clearHeaderBytes + written
    }

    /// Open a full datagram (`header | ciphertext | tag`), returning its header and plaintext.
    package static func open(
        aead: MediaAead,
        key: SymmetricKey,
        datagram: Data
    ) throws -> (header: MediaDatagramHeader, plaintext: Data) {
        try datagram.withUnsafeBytes { raw in
            guard let header = parseHeader(raw) else { throw MediaCryptoError.malformedDatagram }
            let plaintext = try open(aead: aead, key: key, datagram: raw, header: header)
            return (header, plaintext)
        }
    }

    /// Open a datagram where it lies, given its already-parsed header.
    @inlinable
    package static func open(
        aead: MediaAead,
        key: SymmetricKey,
        datagram: UnsafeRawBufferPointer,
        header: MediaDatagramHeader
    ) throws -> Data {
        guard datagram.count >= clearHeaderBytes + authTagBytes else { throw MediaCryptoError.malformedDatagram }
        let aad = UnsafeRawBufferPointer(rebasing: datagram[..<clearHeaderBytes])
        let box = UnsafeRawBufferPointer(rebasing: datagram[clearHeaderBytes...])
        let split = box.count - authTagBytes
        let ciphertext = UnsafeRawBufferPointer(rebasing: box[..<split])
        let tag = UnsafeRawBufferPointer(rebasing: box[split...])
        var nonce = mediaNonceWords(packetNumber: header.packetNumber)
        return try withUnsafeBytes(of: &nonce) { nonceBytes in
            try openBody(aead: aead, key: key, nonce: nonceBytes, aad: aad, ciphertext: ciphertext, tag: tag)
        }
    }

    @inlinable
    static func writeHeader(streamId: UInt32, packetNumber: UInt64, into datagram: UnsafeMutableRawBufferPointer) {
        storeU32BE(streamId, into: datagram, at: 0)
        storeU64BE(packetNumber, into: datagram, at: 4)
    }

    /// 12-byte nonce (`0x00×4 || packetNumber(8 BE)`) laid out in memory wire order.
    @inlinable
    static func mediaNonceWords(packetNumber: UInt64) -> (UInt32, UInt32, UInt32) {
        let high = UInt32(truncatingIfNeeded: packetNumber >> 32)
        let low = UInt32(truncatingIfNeeded: packetNumber)
        return (0, high.bigEndian, low.bigEndian)
    }

    @inlinable
    static func sealBody(
        aead: MediaAead,
        key: SymmetricKey,
        nonce: UnsafeRawBufferPointer,
        aad: UnsafeRawBufferPointer,
        plaintext: UnsafeRawBufferPointer,
        into box: UnsafeMutableRawBufferPointer
    ) throws -> Int {
        switch aead {
        case .aes256Gcm:
            let sealed = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
            let written = sealed.ciphertext.copyBytes(to: box)
            return written + sealed.tag.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: box[written...]))
        case .chacha20Poly1305:
            let sealed = try ChaChaPoly.seal(plaintext, using: key, nonce: ChaChaPoly.Nonce(data: nonce), authenticating: aad)
            let written = sealed.ciphertext.copyBytes(to: box)
            return written + sealed.tag.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: box[written...]))
        }
    }

    @inlinable
    static func openBody(
        aead: MediaAead,
        key: SymmetricKey,
        nonce: UnsafeRawBufferPointer,
        aad: UnsafeRawBufferPointer,
        ciphertext: UnsafeRawBufferPointer,
        tag: UnsafeRawBufferPointer
    ) throws -> Data {
        switch aead {
        case .aes256Gcm:
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: key, authenticating: aad)
        case .chacha20Poly1305:
            let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
            return try ChaChaPoly.open(box, using: key, authenticating: aad)
        }
    }
}

/// 16,384-packet sliding replay window (`satellite/docs/contract.md`, "Datagram").
/// `fresh(_:)` checks before AEAD open without mutating; `accept(_:)` marks only
/// after the tag verifies so a forged datagram can never advance the window.
package struct ReplayWindow: Sendable, Equatable {
    package static let windowSize: UInt64 = 16384
    private static let wordBits: UInt64 = 64
    private static let wordCount = Int(windowSize / wordBits) + 1

    private var words: [UInt64]
    package private(set) var highest: UInt64 = 0
    package private(set) var hasAccepted = false

    package init() {
        words = [UInt64](repeating: 0, count: Self.wordCount)
    }

    package func fresh(_ number: UInt64) -> Bool {
        if !hasAccepted || number > highest {
            return true
        }
        if highest - number > Self.windowSize {
            return false
        }
        return (words[Self.wordIndex(number)] & Self.bitMask(number)) == 0
    }

    package mutating func accept(_ number: UInt64) {
        if !hasAccepted || number > highest {
            advance(to: number)
        } else if highest - number > Self.windowSize {
            return
        }
        words[Self.wordIndex(number)] |= Self.bitMask(number)
    }

    private mutating func advance(to number: UInt64) {
        let fromWord = hasAccepted ? highest / Self.wordBits : 0
        let targetWord = number / Self.wordBits
        let entered = min(targetWord - fromWord, UInt64(Self.wordCount))
        for step in 0 ..< entered {
            words[Int((targetWord - step) % UInt64(Self.wordCount))] = 0
        }
        highest = number
        hasAccepted = true
    }

    private static func wordIndex(_ number: UInt64) -> Int {
        Int((number / wordBits) % UInt64(wordCount))
    }

    private static func bitMask(_ number: UInt64) -> UInt64 {
        UInt64(1) << (number % wordBits)
    }
}

@inlinable
package func storeU16BE(_ value: UInt16, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
    bytes[offset] = UInt8(truncatingIfNeeded: value >> 8)
    bytes[offset + 1] = UInt8(truncatingIfNeeded: value)
}

@inlinable
package func loadU16BE(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
    UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
}

@inlinable
package func storeU64BE(_ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
    storeU32BE(UInt32(truncatingIfNeeded: value >> 32), into: bytes, at: offset)
    storeU32BE(UInt32(truncatingIfNeeded: value), into: bytes, at: offset + 4)
}

@inlinable
package func loadU64BE(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    UInt64(loadU32BE(bytes, at: offset)) << 32 | UInt64(loadU32BE(bytes, at: offset + 4))
}
