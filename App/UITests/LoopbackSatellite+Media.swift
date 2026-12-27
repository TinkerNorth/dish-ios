// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import CryptoKit
import Darwin
import Foundation
import Security
import VideoToolbox

/// Standalone HTTP/1.1 parser, TLS identity import, ChaCha20-Poly1305 / HKDF
/// helpers, and VideoToolbox H.264 Annex-B keyframe encoder used by
/// `LoopbackSatellite` inside `DishUITests`.
enum LoopbackHttp {
    struct Request {
        let method: String
        let path: String
        let query: [String: String]
        let body: Data
    }

    static func parse(_ buffer: Data) -> (Request, Int)? {
        guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)),
              let head = String(bytes: buffer[buffer.startIndex ..< headEnd.lowerBound], encoding: .utf8) else
        {
            return nil
        }
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let parts = lines.removeFirst().split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let contentLength = parseContentLength(lines)
        let bodyStart = headEnd.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= contentLength else { return nil }
        let body = Data(buffer[bodyStart ..< buffer.index(bodyStart, offsetBy: contentLength)])
        let consumed = buffer.distance(from: buffer.startIndex, to: bodyStart) + contentLength
        let (path, query) = parseTarget(String(parts[1]))
        return (Request(method: String(parts[0]), path: path, query: query, body: body), consumed)
    }

    private static func parseContentLength(_ lines: [String]) -> Int {
        for line in lines {
            if let colon = line.firstIndex(of: ":"),
               line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "content-length"
            {
                return Int(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        return 0
    }

    private static func parseTarget(_ target: String) -> (String, [String: String]) {
        let split = target.split(separator: "?", maxSplits: 1)
        let path = String(split[0])
        var query: [String: String] = [:]
        if split.count == 2 {
            for pair in split[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 {
                    query[String(kv[0])] = String(kv[1])
                }
            }
        }
        return (path, query)
    }

    static func parseJSON(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func json(_ status: Int, _ body: String) -> Data {
        let bytes = Data(body.utf8)
        let reason = status == 200 ? "OK" : "Error"
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(bytes.count)\r\nConnection: keep-alive\r\n\r\n"
        return Data(header.utf8) + bytes
    }
}

enum LoopbackCrypto {
    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func unhex(_ string: String) -> Data? {
        guard string.count.isMultiple(of: 2) else { return nil }
        var out = Data(capacity: string.count / 2)
        var idx = string.startIndex
        while idx < string.endIndex {
            let next = string.index(idx, offsetBy: 2)
            guard let byte = UInt8(string[idx ..< next], radix: 16) else { return nil }
            out.append(byte)
            idx = next
        }
        return out
    }

    static func deriveSessionKey(pairingKey: Data, salt: Data, token: UInt32) -> SymmetricKey {
        var info = Data("satellite-session-v1".utf8)
        var be = token.bigEndian
        withUnsafeBytes(of: &be) { info.append(contentsOf: $0) }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: pairingKey),
            salt: salt,
            info: info,
            outputByteCount: 32
        )
    }

    static func sealControlDownlink(
        msgType: UInt16,
        payload: Data,
        key: SymmetricKey,
        token: UInt32,
        counter: UInt32
    ) -> Data? {
        var header = Data(count: 8)
        writeBE32(token, into: &header, at: 0)
        writeBE32(counter, into: &header, at: 4)
        var inner = Data(count: 4 + payload.count)
        inner[0] = UInt8(truncatingIfNeeded: msgType >> 8)
        inner[1] = UInt8(truncatingIfNeeded: msgType)
        inner[2] = UInt8(truncatingIfNeeded: payload.count >> 8)
        inner[3] = UInt8(truncatingIfNeeded: payload.count)
        inner.replaceSubrange(4 ..< (4 + payload.count), with: payload)
        var nonceBytes = Data(count: 12)
        nonceBytes[0] = 0x01
        writeBE32(counter, into: &nonceBytes, at: 8)
        let aad = header.prefix(4)
        guard let nonce = try? ChaChaPoly.Nonce(data: nonceBytes),
              let sealed = try? ChaChaPoly.seal(inner, using: key, nonce: nonce, authenticating: aad) else { return nil }
        return header + sealed.ciphertext + sealed.tag
    }

    static func viewerTagHex(viewerSalt: Data) -> String {
        var input = Data("satellite-viewer-tag".utf8)
        input.append(viewerSalt)
        return hex(Data(SHA256.hash(data: input).prefix(8)))
    }

    static func deriveMediaKey(
        pairingKey: Data,
        streamSalt: Data,
        viewerSalt: Data,
        streamId: UInt32,
        direction: UInt8
    ) -> SymmetricKey {
        var salt = Data()
        salt.append(streamSalt)
        salt.append(viewerSalt)
        var info = Data("satellite-media-v1".utf8)
        info.append(direction)
        var be = streamId.bigEndian
        withUnsafeBytes(of: &be) { info.append(contentsOf: $0) }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: pairingKey),
            salt: salt,
            info: info,
            outputByteCount: 32
        )
    }

    static func sealMedia(key: SymmetricKey, streamId: UInt32, packetNumber: UInt64, plaintext: Data) -> Data? {
        var header = Data(count: 12)
        writeBE32(streamId, into: &header, at: 0)
        writeBE64(packetNumber, into: &header, at: 4)
        var nonceBytes = Data(count: 12)
        writeBE64(packetNumber, into: &nonceBytes, at: 4)
        guard let nonce = try? ChaChaPoly.Nonce(data: nonceBytes),
              let sealed = try? ChaChaPoly.seal(plaintext, using: key, nonce: nonce, authenticating: header) else { return nil }
        return header + sealed.ciphertext + sealed.tag
    }

    static func openMedia(key: SymmetricKey, datagram: Data) -> Data? {
        guard datagram.count >= 12 + 16 else { return nil }
        let header = datagram.prefix(12)
        let pktNum = readBE64(header, at: 4)
        var nonceBytes = Data(count: 12)
        writeBE64(pktNum, into: &nonceBytes, at: 4)
        let cipher = datagram.subdata(in: 12 ..< (datagram.count - 16))
        let tag = datagram.suffix(16)
        guard let nonce = try? ChaChaPoly.Nonce(data: nonceBytes),
              let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: cipher, tag: tag) else { return nil }
        return try? ChaChaPoly.open(box, using: key, authenticating: header)
    }

    static func monotonicUs() -> UInt64 {
        var ts = timespec()
        clock_gettime(CLOCK_UPTIME_RAW, &ts)
        return UInt64(ts.tv_sec) * 1_000_000 + UInt64(ts.tv_nsec) / 1000
    }

    static func writeBE32(_ value: UInt32, into data: inout Data, at offset: Int) {
        data[offset] = UInt8(truncatingIfNeeded: value >> 24)
        data[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
        data[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
        data[offset + 3] = UInt8(truncatingIfNeeded: value)
    }

    static func writeBE64(_ value: UInt64, into data: inout Data, at offset: Int) {
        for idx in 0 ..< 8 {
            data[offset + idx] = UInt8(truncatingIfNeeded: value >> (56 - idx * 8))
        }
    }

    static func readBE32(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24) | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8) | UInt32(data[base + 3])
    }

    static func readBE64(_ data: Data, at offset: Int) -> UInt64 {
        let base = data.startIndex + offset
        var value: UInt64 = 0
        for idx in 0 ..< 8 {
            value = (value << 8) | UInt64(data[base + idx])
        }
        return value
    }
}

enum LoopbackMediaCodec {
    private static let shardLimit = 1000

    static func buildVideoPackets(frame: UInt32, annexB: Data, sendTimeUs: UInt32) -> [Data] {
        let total = annexB.count
        guard total > 0 else { return [] }
        let dataShards = max(1, (total + shardLimit - 1) / shardLimit)
        let shardSize = (total + dataShards - 1) / dataShards
        var out: [Data] = []
        for idx in 0 ..< dataShards {
            let start = idx * shardSize
            let end = min(start + shardSize, total)
            let payload = start < total ? annexB.subdata(in: start ..< end) : Data()
            var pkt = Data(count: 32 + payload.count)
            pkt[0] = 0x01
            pkt[1] = 0x01
            LoopbackCrypto.writeBE32(frame, into: &pkt, at: 4)
            LoopbackCrypto.writeBE32(0, into: &pkt, at: 8)
            LoopbackCrypto.writeBE32(UInt32(total), into: &pkt, at: 12)
            pkt[16] = UInt8(truncatingIfNeeded: dataShards >> 8)
            pkt[17] = UInt8(truncatingIfNeeded: dataShards)
            pkt[20] = UInt8(truncatingIfNeeded: idx >> 8)
            pkt[21] = UInt8(truncatingIfNeeded: idx)
            LoopbackCrypto.writeBE32(sendTimeUs, into: &pkt, at: 24)
            LoopbackCrypto.writeBE32(1000, into: &pkt, at: 28)
            pkt.replaceSubrange(32 ..< (32 + payload.count), with: payload)
            out.append(pkt)
        }
        return out
    }

    static func encodeSingleH264Keyframe(width: Int32, height: Int32) throws -> Data {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr, let encoder = session else {
            throw NSError(domain: "LoopbackMediaCodec", code: Int(status))
        }
        defer { VTCompressionSessionInvalidate(encoder) }
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTCompressionSessionPrepareToEncodeFrames(encoder)

        let pixelBuffer = try makeNV12PixelBuffer(width: width, height: height)
        final class Box: @unchecked Sendable {
            var data = Data()
        }
        let result = Box()
        let props = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
        _ = VTCompressionSessionEncodeFrame(
            encoder,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: .zero,
            duration: .invalid,
            frameProperties: props,
            infoFlagsOut: nil
        ) { encodeStatus, _, sampleBuffer in
            guard encodeStatus == noErr, let sampleBuffer else { return }
            result.data = Self.sampleBufferToAnnexB(sampleBuffer)
        }
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
        return result.data
    }

    private static func makeNV12PixelBuffer(width: Int32, height: Int32) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let created = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Int(width),
            Int(height),
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            nil,
            &buffer
        )
        guard created == kCVReturnSuccess, let pixelBuffer = buffer else {
            throw NSError(domain: "LoopbackMediaCodec", code: -1)
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
            memset(yBase, 80, CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) * Int(height))
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
            memset(uvBase, 128, CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1) * Int(height / 2))
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        return pixelBuffer
    }

    private static func sampleBufferToAnnexB(_ sampleBuffer: CMSampleBuffer) -> Data {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return Data() }
        var out = Data()
        appendParameterSets(from: format, into: &out)
        appendNalUnits(from: dataBuffer, into: &out)
        return out
    }

    private static func appendParameterSets(from format: CMFormatDescription, into out: inout Data) {
        let startCode = Data([0, 0, 0, 1])
        var paramCount = 0
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &paramCount,
            nalUnitHeaderLengthOut: nil
        )
        for idx in 0 ..< paramCount {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            let ok = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format,
                parameterSetIndex: idx,
                parameterSetPointerOut: &ptr,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            )
            if ok == noErr, let ptr, size > 0 {
                out.append(startCode)
                out.append(ptr, count: size)
            }
        }
    }

    private static func appendNalUnits(from dataBuffer: CMBlockBuffer, into out: inout Data) {
        let startCode = Data([0, 0, 0, 1])
        var totalLength = 0
        var rawPtr: UnsafeMutablePointer<CChar>?
        let status = CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &rawPtr
        )
        guard status == kCMBlockBufferNoErr, let rawPtr else { return }
        let bytes = UnsafeRawBufferPointer(start: rawPtr, count: totalLength)
        var offset = 0
        while offset + 4 <= totalLength {
            let nalLen = (Int(bytes[offset]) << 24) | (Int(bytes[offset + 1]) << 16)
                | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard nalLen > 0, offset + nalLen <= totalLength else { break }
            out.append(startCode)
            if let base = bytes.baseAddress {
                out.append(base.advanced(by: offset).assumingMemoryBound(to: UInt8.self), count: nalLen)
            }
            offset += nalLen
        }
    }
}

enum LoopbackTlsIdentity {
    private static let pkcs12Base64 = """
    MIIDegIBAzCCAzgGCSqGSIb3DQEHAaCCAykEggMlMIIDITCCAhcGCSqGSIb3DQEHBqCCAggwggIEAgEAMIIB/QYJKoZIhvcNAQcBMBwGCiqGSIb3DQEMAQYw\
    DgQIL1OHWvBO2s8CAggAgIIB0GLuYuJiGh8nL39NhCwKs4C5ZfN3LQNodh9y4lz2F6a5dTjV05rqINjJ7JuYtVRo8qMSsDzX+Q5rdYtsLbv7nny0mnLkCgKM\
    IEu3XOOn+QVYg9fNw8DeyjBqgUQOhxqZnWgZbVClhn8syOcHUaci9SWrAnJbhpWXQZThyPLSMJatA3cFVqlWg5NPrv+GvCklXJnsrz85EuPcFqtYUUkv2vtz\
    41GRBqeh8JB5aDkq2SE0Z7yON21V8jHkoDz+N3CpA+rlO5DPPz7UEb674Q9j1WYOOk32sH4tkmN8d4N8GP3SyxE9rdK4bEesBlbAibml6jWvqkw+YDWfZhRX\
    JdB13PQb85S6VlEDxzT5k9UiLfB9+ZqtvcanupquFdMGeVel9Xe/hV+nAbXCTf+/19sRpNOsyq7kGvaI9L8NzRi6bnN4QVlors+RF1h/L+gwSkJaWP3n5+Yb\
    2PZuzbGQ6VIIj7JRPH1Ky6b0VtHmCdH/Pzqgo9GF818fNkiTrELIMgBte7mG6Qg8avSprF0TRj11qPoGE4ckzYfxUOG6zrMmRvTpRbM3ypXfXLgnmm6+YIju\
    3GNGPZVCDFqOsKkW+eCbSDS1fE0Ldz4LcDB6FTY1DBhRMIIBAgYJKoZIhvcNAQcBoIH0BIHxMIHuMIHrBgsqhkiG9w0BDAoBAqCBtDCBsTAcBgoqhkiG9w0B\
    DAEDMA4ECJB8VNBLHg9CAgIIAASBkMlB1za51pqSI4bpRMhLl8sc5U4h7rHUGEaxR+w8/b1PHU3hZiSabfRtCBe0LoLJqMQTP4eFac7pC0Ue0rHQQlIco+26\
    hzKCljuB0uDUwvuRTYQD9A0TKlR2PU/btfsVlIkbXOfMmEw4WHGzt/WgG6Of6mjs+Jpd22V0O1YsYXSiD0jYqQDkndcwcgYS4exYyjElMCMGCSqGSIb3DQEJ\
    FTEWBBRlsx3SVenl6E11UpM5CF2IWUPTsTA5MCEwCQYFKw4DAhoFAAQUwaVM+2L25buTvIkRc9vGKYNXRA0EECEnvQk6vBIHJk/EHrQ5jOICAggA
    """

    static func importTestIdentity() throws -> SecIdentity {
        guard let blob = Data(base64Encoded: pkcs12Base64) else {
            throw NSError(domain: "LoopbackTlsIdentity", code: 1)
        }
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: "fake"] as CFDictionary
        let status = SecPKCS12Import(blob as CFData, options, &items)
        guard status == errSecSuccess,
              let first = (items as? [[String: Any]])?.first,
              let identityRef = first[kSecImportItemIdentity as String] as AnyObject?,
              CFGetTypeID(identityRef) == SecIdentityGetTypeID() else
        {
            throw NSError(domain: "LoopbackTlsIdentity", code: Int(status))
        }
        return unsafeDowncast(identityRef, to: SecIdentity.self)
    }
}
