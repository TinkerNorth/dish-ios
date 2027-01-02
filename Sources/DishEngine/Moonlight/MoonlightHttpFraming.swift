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

    enum HeadParseResult: Equatable {
        case incomplete
        case parsed(Head)
        case invalid(MoonlightHttpError)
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
    /// not or when the head itself is malformed.
    static func parseHead(_ buffer: Data) -> Head? {
        guard case let .parsed(head) = parseHeadResult(buffer) else { return nil }
        return head
    }

    /// Strict RFC 9112 head parse distinguishing incomplete data from malformed/oversized heads.
    static func parseHeadResult(_ buffer: Data) -> HeadParseResult {
        guard let end = headEnd(buffer) else { return .incomplete }
        guard end.headLength <= maxHeadBytes else { return .invalid(.payloadTooLarge) }
        guard let rawLines = splitHeaderLines(buffer.prefix(end.headLength)), let statusLine = rawLines.first,
              let status = parseStatus(statusLine) else
        {
            return .invalid(.malformed)
        }
        switch parseHeaderFields(Array(rawLines.dropFirst())) {
        case let .failure(error):
            return .invalid(error)
        case let .success(headers):
            return .parsed(Head(status: status, headers: headers, bodyStart: end.bodyStart))
        }
    }

    /// Splits HTTP head bytes on raw `0x0A` (stripping optional trailing `0x0D`) so
    /// Swift `String` does not treat `\r\n` as a single extended grapheme cluster.
    private static func splitHeaderLines(_ headBytes: Data.SubSequence) -> [String]? {
        let slices = headBytes.split(separator: 0x0A, omittingEmptySubsequences: false)
        var lines: [String] = []
        lines.reserveCapacity(slices.count)
        for slice in slices {
            let trimmed = slice.last == 0x0D ? slice.dropLast() : slice
            guard let line = String(bytes: trimmed, encoding: .utf8) else {
                return nil
            }
            lines.append(line)
        }
        return lines
    }

    /// Whether the head has ended within the size a host is allowed.
    static func headOverflowed(_ buffer: Data) -> Bool {
        headEnd(buffer) == nil && buffer.count >= maxHeadBytes
    }

    /// The reply once the head is in and the body is framed complete, enforcing
    /// complete image container validation on `/appasset` responses.
    static func reading(
        _ received: Data,
        closed: Bool,
        isAppAsset: Bool = false
    ) -> HostExchange<MoonlightHttpReply>.Reading {
        switch parseHeadResult(received) {
        case .incomplete:
            if headOverflowed(received) {
                return .done(.payloadTooLarge)
            }
            return closed && !received.isEmpty ? .done(.malformed) : .incomplete
        case let .invalid(error):
            return .done(error == .payloadTooLarge ? .payloadTooLarge : .malformed)
        case let .parsed(head):
            return finishReading(head: head, received: received, closed: closed, isAppAsset: isAppAsset)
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
            return parseContentLength(rawLength)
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
    /// its exact CRLF, down to the zero chunk and terminating blank line;
    /// rejects oversized chunks/totals with `.payloadTooLarge` and
    /// malformed/truncated streams with `.malformed`.
    static func decodeChunked(_ bytes: Data, closed: Bool) -> Result<FramedBody, MoonlightHttpError> {
        guard bytes.count <= maxBufferBytes else { return .failure(.payloadTooLarge) }
        var out = Data()
        var cursor = bytes.startIndex
        while true {
            guard let lineEnd = bytes[cursor...].firstIndex(of: 0x0A) else {
                if bytes.distance(from: cursor, to: bytes.endIndex) > maxChunkLineBytes {
                    return .failure(.malformed)
                }
                return closed ? .failure(.malformed) : .success(FramedBody(body: out, complete: false))
            }
            let sizeResult = parseChunkSize(bytes[cursor ..< lineEnd], accumulated: out.count)
            switch sizeResult {
            case let .failure(error):
                return .failure(error)
            case .success(0):
                let trailerStart = bytes.index(after: lineEnd)
                return consumeChunkTrailers(bytes, from: trailerStart, out: out, closed: closed)
            case let .success(size):
                switch consumeChunkPayload(bytes, lineEnd: lineEnd, size: size, out: &out, closed: closed) {
                case let .failure(error):
                    return .failure(error)
                case let .success(nextCursor?):
                    cursor = nextCursor
                case .success(nil):
                    return .success(FramedBody(body: out, complete: false))
                }
            }
        }
    }
}

private extension MoonlightHttpFraming {
    static func finishReading(
        head: Head,
        received: Data,
        closed: Bool,
        isAppAsset: Bool
    ) -> HostExchange<MoonlightHttpReply>.Reading {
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

    static func parseHeaderFields(_ lines: [String]) -> Result<[String: String], MoonlightHttpError> {
        var headers: [String: String] = [:]
        for line in lines {
            if line.isEmpty {
                continue
            }
            guard let first = line.utf8.first, first != 0x20, first != 0x09, let colon = line.firstIndex(of: ":"),
                  colon > line.startIndex else { return .failure(.malformed) }
            let rawName = line[..<colon]
            guard isValidHeaderName(rawName) else { return .failure(.malformed) }
            let name = rawName.lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "content-length" {
                guard mergeContentLength(into: &headers, value: value) else { return .failure(.malformed) }
            } else if name == "transfer-encoding", let existing = headers[name] {
                headers[name] = "\(existing), \(value)"
            } else {
                headers[name] = value
            }
        }
        return .success(headers)
    }

    static func mergeContentLength(into headers: inout [String: String], value: String) -> Bool {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = parts.first, !first.isEmpty, parts.allSatisfy({ $0 == first }) else {
            return false
        }
        if let existing = headers["content-length"], existing != first {
            return false
        }
        headers["content-length"] = first
        return true
    }

    static func parseContentLength(_ rawLength: String) -> Framing {
        let parts = rawLength.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let trimmed = parts.first, !trimmed.isEmpty, parts.allSatisfy({ $0 == trimmed }),
              trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else
        {
            return .invalid(.malformed)
        }
        guard let length = Int(trimmed) else { return .invalid(.payloadTooLarge) }
        return length > maxBodyBytes ? .invalid(.payloadTooLarge) : .contentLength(length)
    }

    static func parseChunkSize(_ rawLine: Data.SubSequence, accumulated: Int) -> Result<Int, MoonlightHttpError> {
        guard let line = String(bytes: rawLine, encoding: .utf8) else { return .failure(.malformed) }
        let sizeText = line.split(separator: ";", omittingEmptySubsequences: false)
            .first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard !sizeText.isEmpty, sizeText.allSatisfy(\.isHexDigit) else {
            return .failure(.malformed)
        }
        guard let parsedSize = UInt64(sizeText, radix: 16),
              parsedSize <= UInt64(maxBodyBytes - accumulated) else
        {
            return .failure(.payloadTooLarge)
        }
        return .success(Int(parsedSize))
    }

    static func consumeChunkPayload(
        _ bytes: Data,
        lineEnd: Data.Index,
        size: Int,
        out: inout Data,
        closed: Bool
    ) -> Result<Data.Index?, MoonlightHttpError> {
        let chunkStart = bytes.index(after: lineEnd)
        let available = bytes.distance(from: chunkStart, to: bytes.endIndex)
        guard available >= size + 2 else {
            if closed {
                return .failure(.malformed)
            }
            out.append(contentsOf: bytes[chunkStart...].prefix(size))
            return .success(nil)
        }
        let chunkEnd = bytes.index(chunkStart, offsetBy: size)
        let crIndex = chunkEnd
        let lfIndex = bytes.index(after: crIndex)
        guard bytes[crIndex] == 0x0D, bytes[lfIndex] == 0x0A else {
            return .failure(.malformed)
        }
        out.append(bytes[chunkStart ..< chunkEnd])
        return .success(bytes.index(after: lfIndex))
    }

    static func consumeChunkTrailers(
        _ bytes: Data,
        from start: Data.Index,
        out: Data,
        closed: Bool
    ) -> Result<FramedBody, MoonlightHttpError> {
        var cursor = start
        while true {
            guard let lineEnd = bytes[cursor...].firstIndex(of: 0x0A) else {
                if bytes.distance(from: start, to: bytes.endIndex) > maxHeadBytes {
                    return .failure(.malformed)
                }
                return closed ? .failure(.malformed) : .success(FramedBody(body: out, complete: false))
            }
            if bytes.distance(from: start, to: lineEnd) > maxHeadBytes {
                return .failure(.malformed)
            }
            let slice = bytes[cursor ..< lineEnd]
            if slice.isEmpty || (slice.count == 1 && slice[slice.startIndex] == 0x0D) {
                return .success(FramedBody(body: out, complete: true))
            }
            cursor = bytes.index(after: lineEnd)
        }
    }

    static let headerTokenSymbols: Set<UInt8> = [
        0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B,
        0x2D, 0x2E, 0x5E, 0x5F, 0x60, 0x7C, 0x7E
    ]

    static func isValidHeaderName(_ name: Substring) -> Bool {
        guard !name.isEmpty else { return false }
        return name.utf8.allSatisfy { byte in
            (0x30 ... 0x39).contains(byte)
                || (0x41 ... 0x5A).contains(byte)
                || (0x61 ... 0x7A).contains(byte)
                || headerTokenSymbols.contains(byte)
        }
    }

    static func headEnd(_ buffer: Data) -> (headLength: Int, bodyStart: Int)? {
        let crlf = buffer.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A]))
        let lf = buffer.range(of: Data([0x0A, 0x0A]))
        switch (crlf, lf) {
        case let (crlf?, lf?):
            let earliest = crlf.lowerBound <= lf.lowerBound ? crlf : lf
            return (earliest.lowerBound, earliest.upperBound)
        case let (crlf?, nil):
            return (crlf.lowerBound, crlf.upperBound)
        case let (nil, lf?):
            return (lf.lowerBound, lf.upperBound)
        case (nil, nil):
            return nil
        }
    }

    /// `HTTP/1.1 200 OK` → 200; anything that is not a status line → nil.
    static func parseStatus(_ line: String) -> Int? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let status = Int(parts[1]), (100 ... 599).contains(status) else { return nil }
        return status
    }
}
