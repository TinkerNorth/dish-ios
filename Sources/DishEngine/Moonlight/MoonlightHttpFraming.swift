// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The text of one HTTP/1.1 exchange with a Moonlight host, pure so it is
// tested without a socket: the request head the transport writes, and the
// reply's head and body framing, in the precedence RFC 9112 gives it:
// chunked wins over Content-Length, and with neither the body runs to the
// close the request asked for.

import DishCore
import Foundation

enum MoonlightHttpError: Error, Equatable, Sendable {
    case payloadTooLarge
    case malformed
}

enum MoonlightHttpFraming {
    static let userAgent = "Dish/1.0"
    static let maxHeadBytes = 16 * 1024
    static let maxBodyBytes = AppArtworkValidation.maxImageBytes
    static let maxBufferBytes = maxHeadBytes + maxBodyBytes
    static let maxChunkLineBytes = 4 * 1024

    struct Head: Equatable, Sendable {
        var status: Int
        var headers: [String: String]
        /// Where the body starts in the buffer the head was parsed from.
        var bodyStart: Int
    }

    enum Framing: Equatable {
        case chunked
        case contentLength(Int)
        case untilClose
        case invalid(MoonlightHttpError)
    }

    struct FramedBody: Equatable {
        var body: Data
        var complete: Bool
    }

    /// `GET`, the host with its port when it is not the scheme default, and
    /// `Connection: close` so the host drops its half once it has answered.
    static func requestHead(_ request: MoonlightHttpRequest) -> Data {
        let host = uriHost(request.host)
        let defaultPort: UInt16 = request.tls ? 443 : 80
        let authority = request.port == defaultPort ? host : "\(host):\(request.port)"
        let lines = [
            "GET \(request.pathAndQuery) HTTP/1.1",
            "Host: \(authority)",
            "User-Agent: \(userAgent)",
            "Accept: */*",
            "Connection: close"
        ]
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    /// The reply's head once the blank line has arrived; nil while it has
    /// not. CRLF or bare LF both end a line; header names read lowercase.
    static func parseHead(_ buffer: Data) -> Head? {
        guard let end = headEnd(buffer), let text = String(bytes: buffer.prefix(end.headLength), encoding: .utf8) else { return nil }
        var lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        guard !lines.isEmpty, let status = parseStatus(lines.removeFirst()) else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon > line.startIndex else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
        }
        return Head(status: status, headers: headers, bodyStart: end.bodyStart)
    }

    /// Whether the head has ended within the size a host is allowed.
    static func headOverflowed(_ buffer: Data) -> Bool {
        headEnd(buffer) == nil && buffer.count >= maxHeadBytes
    }

    /// The reply once the head is in and the body is framed complete, enforcing
    /// magic-byte image validation on `/appasset` responses.
    static func reading(
        _ received: Data,
        closed: Bool,
        isAppAsset: Bool = false
    ) -> HostExchange<MoonlightHttpReply>.Reading {
        guard let head = parseHead(received) else {
            return headOverflowed(received) ? .done(.payloadTooLarge) : .incomplete
        }
        let bodyBytes = received.dropFirst(head.bodyStart)
        switch body(framing(head), from: bodyBytes, closed: closed) {
        case .failure(.payloadTooLarge):
            return .done(.payloadTooLarge)
        case .failure(.malformed):
            return .done(.malformed)
        case let .success(framed):
            guard framed.complete else { return .incomplete }
            if isAppAsset, (200 ... 299).contains(head.status), !AppArtworkValidation.isValidImagePayload(framed.body) {
                return .done(MoonlightHttpReply(status: 415, body: "", bodyData: Data()))
            }
            return .done(MoonlightHttpReply(
                status: head.status,
                body: String(bytes: framed.body, encoding: .utf8) ?? "",
                bodyData: framed.body
            ))
        }
    }

    static func framing(_ head: Head) -> Framing {
        if let rawTransferEncoding = head.headers["transfer-encoding"] {
            let codings = rawTransferEncoding
                .split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            return codings == ["chunked"] ? .chunked : .invalid(.malformed)
        }
        if let rawLength = head.headers["content-length"] {
            let trimmed = rawLength.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return .invalid(.malformed) }
            if let length = Int(trimmed) {
                guard length >= 0 else { return .invalid(.malformed) }
                return length > maxBodyBytes ? .invalid(.payloadTooLarge) : .contentLength(length)
            }
            let isUnsignedIntegerOverflow = trimmed.allSatisfy { $0.isASCII && $0.isNumber }
            return .invalid(isUnsignedIntegerOverflow ? .payloadTooLarge : .malformed)
        }
        return .untilClose
    }

    /// The body so far and whether it is complete, for the bytes after the head.
    /// Rejects oversized payloads with `.payloadTooLarge` and truncated/malformed
    /// framing with `.malformed`.
    static func body(_ framing: Framing, from bytes: Data, closed: Bool) -> Result<FramedBody, MoonlightHttpError> {
        switch framing {
        case let .invalid(error):
            return .failure(error)
        case let .contentLength(length):
            guard length >= 0, length <= maxBodyBytes else { return .failure(.payloadTooLarge) }
            if bytes.count >= length {
                return .success(FramedBody(body: Data(bytes.prefix(length)), complete: true))
            }
            return closed
                ? .failure(.malformed)
                : .success(FramedBody(body: Data(bytes), complete: false))
        case .untilClose:
            guard bytes.count <= maxBodyBytes else { return .failure(.payloadTooLarge) }
            return .success(FramedBody(body: Data(bytes), complete: closed))
        case .chunked:
            return decodeChunked(bytes, closed: closed)
        }
    }

    /// Chunk size lines in hex (an extension after `;` ignored), a chunk,
    /// its CRLF, down to the zero chunk; rejects oversized chunks/totals with
    /// `.payloadTooLarge` and malformed/truncated streams with `.malformed`.
    static func decodeChunked(_ bytes: Data, closed: Bool) -> Result<FramedBody, MoonlightHttpError> {
        guard bytes.count <= maxBufferBytes else { return .failure(.payloadTooLarge) }
        var out = Data()
        var cursor = bytes.startIndex
        while true {
            guard let lineEnd = bytes[cursor...].firstIndex(of: 0x0A) else {
                if bytes.distance(from: cursor, to: bytes.endIndex) > maxChunkLineBytes {
                    return .failure(.malformed)
                }
                return closed
                    ? .failure(.malformed)
                    : .success(FramedBody(body: out, complete: false))
            }
            let line = String(bytes: bytes[cursor ..< lineEnd], encoding: .utf8) ?? ""
            let sizeText = line.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            guard !sizeText.isEmpty, sizeText.allSatisfy(\.isHexDigit) else {
                return .failure(.malformed)
            }
            guard let parsedSize = UInt64(sizeText, radix: 16),
                  parsedSize <= UInt64(maxBodyBytes - out.count) else
            {
                return .failure(.payloadTooLarge)
            }
            let size = Int(parsedSize)
            if size == 0 {
                return .success(FramedBody(body: out, complete: true))
            }
            let chunkStart = bytes.index(after: lineEnd)
            let available = bytes.distance(from: chunkStart, to: bytes.endIndex)
            guard available >= size + 2 else {
                if closed {
                    return .failure(.malformed)
                }
                let partial = bytes[chunkStart...].prefix(size)
                return .success(FramedBody(body: out + partial, complete: false))
            }
            let chunkEnd = bytes.index(chunkStart, offsetBy: size)
            out.append(bytes[chunkStart ..< chunkEnd])
            cursor = bytes.index(chunkEnd, offsetBy: 2)
        }
    }

    private static func headEnd(_ buffer: Data) -> (headLength: Int, bodyStart: Int)? {
        if let range = buffer.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) {
            return (range.lowerBound, range.upperBound)
        }
        if let range = buffer.range(of: Data([0x0A, 0x0A])) {
            return (range.lowerBound, range.upperBound)
        }
        return nil
    }

    /// `HTTP/1.1 200 OK` → 200; anything that is not a status line → nil.
    private static func parseStatus(_ line: String) -> Int? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let status = Int(parts[1]), (100 ... 599).contains(status) else { return nil }
        return status
    }
}
