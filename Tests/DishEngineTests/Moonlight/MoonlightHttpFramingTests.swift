// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The text of one exchange, without a socket: the head the dish writes and
/// the three ways a host's body is framed.
final class MoonlightHttpFramingTests: XCTestCase {

    func testTheRequestHeadNamesTheHostWithItsPortAndAsksForTheClose() {
        let request = MoonlightHttpRequest(host: "192.168.1.20", port: 47989, tls: false, pathAndQuery: "/serverinfo?uniqueid=u&uuid=n")
        let head = String(bytes: MoonlightHttpFraming.requestHead(request), encoding: .utf8)
        XCTAssertEqual(
            head,
            "GET /serverinfo?uniqueid=u&uuid=n HTTP/1.1\r\nHost: 192.168.1.20:47989\r\n"
                + "User-Agent: Dish/1.0\r\nAccept: */*\r\nConnection: close\r\n\r\n"
        )
        let scheme = MoonlightHttpRequest(host: "pc", port: 80, tls: false, pathAndQuery: "/")
        XCTAssertTrue(
            String(bytes: MoonlightHttpFraming.requestHead(scheme), encoding: .utf8)?.contains("Host: pc\r\n") ?? false,
            "the plain scheme default rides bare"
        )
        let tlsDefault = MoonlightHttpRequest(host: "pc", port: 443, tls: true, pathAndQuery: "/")
        XCTAssertTrue(
            String(bytes: MoonlightHttpFraming.requestHead(tlsDefault), encoding: .utf8)?.contains("Host: pc\r\n") ?? false,
            "the TLS default port 443 rides bare"
        )
        let ipv6 = MoonlightHttpRequest(host: "fd00::1", port: 47989, tls: false, pathAndQuery: "/")
        XCTAssertTrue(
            String(bytes: MoonlightHttpFraming.requestHead(ipv6), encoding: .utf8)?.contains("Host: [fd00::1]:47989\r\n") ?? false,
            "bare IPv6 hosts are bracketed in Host"
        )
    }

    func testTheHeadParsesInEitherLineEndingWithLowercaseNames() throws {
        let crlf = Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nX-Thing: a b \r\n\r\nhello".utf8)
        let head = try XCTUnwrap(MoonlightHttpFraming.parseHead(crlf))
        XCTAssertEqual(head.status, 200)
        XCTAssertEqual(head.headers["content-length"], "5")
        XCTAssertEqual(head.headers["x-thing"], "a b")
        XCTAssertEqual(head.bodyStart, crlf.count - 5)
        let bare = try XCTUnwrap(MoonlightHttpFraming.parseHead(Data("HTTP/1.0 404 Not Found\nContent-Length: 0\n\n".utf8)))
        XCTAssertEqual(bare.status, 404)
        XCTAssertNil(MoonlightHttpFraming.parseHead(Data("HTTP/1.1 200 OK\r\nContent-Length".utf8)), "not ended yet")
        XCTAssertNil(MoonlightHttpFraming.parseHead(Data("RTSP/1.0 200 OK\r\n\r\n".utf8)), "not HTTP")
        XCTAssertNil(MoonlightHttpFraming.parseHead(Data("HTTP/1.1 999 Odd\r\n\r\n".utf8)))
        XCTAssertFalse(MoonlightHttpFraming.headOverflowed(Data(repeating: 0x41, count: 100)))
        XCTAssertTrue(MoonlightHttpFraming.headOverflowed(Data(repeating: 0x41, count: MoonlightHttpFraming.maxHeadBytes)))
    }

    func testFramingPrecedenceAndTheThreeBodies() throws {
        let chunkedHead = MoonlightHttpFraming.Head(
            status: 200,
            headers: ["transfer-encoding": "Chunked", "content-length": "99"],
            bodyStart: 0
        )
        XCTAssertEqual(MoonlightHttpFraming.framing(chunkedHead), .chunked, "chunked wins")
        XCTAssertEqual(MoonlightHttpFraming.maxBodyBytes, 4 * 1024 * 1024)
        XCTAssertEqual(
            MoonlightHttpFraming.framing(.init(status: 200, headers: ["content-length": "12"], bodyStart: 0)),
            .contentLength(12)
        )
        XCTAssertEqual(
            MoonlightHttpFraming.framing(.init(status: 200, headers: ["content-length": "4194305"], bodyStart: 0)),
            .invalid(.payloadTooLarge),
            "Content-Length > 4 MiB must reject instead of silently clamping"
        )
        XCTAssertEqual(MoonlightHttpFraming.framing(.init(status: 200, headers: [:], bodyStart: 0)), .untilClose)
        let counted = try MoonlightHttpFraming.body(.contentLength(5), from: Data("hel".utf8), closed: false).get()
        XCTAssertFalse(counted.complete)
        try assertFramed(
            MoonlightHttpFraming.body(.contentLength(5), from: Data("hello!".utf8), closed: false).get(),
            Data("hello".utf8),
            complete: true
        )
        try XCTAssertEqual(MoonlightHttpFraming.body(.untilClose, from: Data("abc".utf8), closed: false).get().complete, false)
        try assertFramed(
            MoonlightHttpFraming.body(.untilClose, from: Data("abc".utf8), closed: true).get(),
            Data("abc".utf8),
            complete: true
        )
        XCTAssertEqual(
            MoonlightHttpFraming.body(.invalid(.payloadTooLarge), from: Data(), closed: false),
            .failure(.payloadTooLarge)
        )
        XCTAssertEqual(
            MoonlightHttpFraming.body(.untilClose, from: Data(count: MoonlightHttpFraming.maxBodyBytes + 1), closed: false),
            .failure(.payloadTooLarge)
        )
    }

    func testMalformedAndTruncatedContentLengthFailWithMalformed() {
        XCTAssertEqual(
            MoonlightHttpFraming.framing(.init(status: 200, headers: ["content-length": "999999999999999999999999"], bodyStart: 0)),
            .invalid(.payloadTooLarge)
        )
        for bad in ["", "-1", "abc"] {
            XCTAssertEqual(
                MoonlightHttpFraming.framing(.init(status: 200, headers: ["content-length": bad], bodyStart: 0)),
                .invalid(.malformed),
                "Content-Length '\(bad)' must fail as malformed"
            )
        }
        XCTAssertEqual(
            MoonlightHttpFraming.body(.invalid(.malformed), from: Data(), closed: false),
            .failure(.malformed)
        )
        XCTAssertEqual(
            MoonlightHttpFraming.body(.contentLength(5), from: Data("hel".utf8), closed: true),
            .failure(.malformed),
            "a truncated Content-Length body on EOF is malformed, never complete"
        )
    }

    private func assertFramed(
        _ framed: MoonlightHttpFraming.FramedBody,
        _ body: Data,
        complete: Bool,
        _ message: String = "",
        line: UInt = #line
    ) {
        XCTAssertEqual(framed.body, body, message, line: line)
        XCTAssertEqual(framed.complete, complete, message, line: line)
    }

    func testChunkedBodiesWithExtensionsCutsShortAndRejectsOversizedChunks() throws {
        let whole = Data("5;ext=1\r\nhello\r\n6\r\n world\r\n0\r\n\r\n".utf8)
        try assertFramed(MoonlightHttpFraming.decodeChunked(whole, closed: false).get(), Data("hello world".utf8), complete: true)
        let partial = Data("5\r\nhel".utf8)
        try assertFramed(
            MoonlightHttpFraming.decodeChunked(partial, closed: false).get(),
            Data("hel".utf8),
            complete: false,
            "waiting on the rest"
        )
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunked(partial, closed: true),
            .failure(.malformed),
            "truncated chunk on EOF is malformed"
        )
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunked(Data("5\r\nhello\r\n".utf8), closed: true),
            .failure(.malformed),
            "unterminated chunked body missing zero chunk on EOF is malformed"
        )
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunked(Data("zz\r\n".utf8), closed: false),
            .failure(.malformed),
            "a size that is not hex is malformed"
        )
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunked(Data(repeating: 0x31, count: MoonlightHttpFraming.maxChunkLineBytes + 1), closed: false),
            .failure(.malformed),
            "oversized chunk size line is malformed"
        )
        try XCTAssertEqual(MoonlightHttpFraming.decodeChunked(Data("5".utf8), closed: false).get().complete, false, "no line yet")
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunked(Data("5".utf8), closed: true),
            .failure(.malformed),
            "truncated chunk line on EOF is malformed"
        )
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunked(Data("1F400000\r\n".utf8), closed: false),
            .failure(.payloadTooLarge),
            "500 MiB chunk header must fail immediately with payloadTooLarge"
        )
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunked(Data("FFFFFFFFFFFFFFFFFF\r\n".utf8), closed: false),
            .failure(.payloadTooLarge)
        )
    }

    func testTransferEncodingMustBeStrictlyChunked() {
        func framing(for header: String) -> MoonlightHttpFraming.Framing {
            MoonlightHttpFraming.framing(
                MoonlightHttpFraming.Head(status: 200, headers: ["transfer-encoding": header], bodyStart: 0)
            )
        }

        XCTAssertEqual(framing(for: "chunked"), .chunked)
        XCTAssertEqual(framing(for: "  CHUNKED  "), .chunked)
        for bad in ["gzip, chunked", "deflate, chunked", "chunked, gzip", "chunked, chunked", "x-chunked", "gzip", "", "chunked,"] {
            XCTAssertEqual(framing(for: bad), .invalid(.malformed), "Transfer-Encoding '\(bad)' must be rejected as malformed")
        }
    }

    func testStrictHeaderParsingAndChunkedTrailersRejectMalformedResponses() {
        let cases: [(String, String)] = [
            ("bad status", "RTSP/1.0 200 OK\r\n\r\n"),
            ("obs-fold", "HTTP/1.1 200 OK\r\nX-A: one\r\n two\r\n\r\n"),
            ("space before colon", "HTTP/1.1 200 OK\r\nTransfer-Encoding : chunked\r\n\r\n0\r\n\r\n"),
            ("missing colon", "HTTP/1.1 200 OK\r\nBrokenHeader\r\n\r\n"),
            ("conflicting content-length", "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 10\r\n\r\nhello"),
            ("comma conflicting content-length", "HTTP/1.1 200 OK\r\nContent-Length: 5, 10\r\n\r\nhello"),
            ("duplicate transfer-encoding", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"),
            ("chunk missing CRLF", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhelloXX0\r\n\r\n"),
            ("empty chunk size with hex extension", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n;a\r\n0123456789\r\n0\r\n\r\n"),
            ("zero chunk missing final CRLF", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n")
        ]
        for (label, raw) in cases {
            XCTAssertEqual(
                MoonlightHttpFraming.reading(Data(raw.utf8), closed: true),
                .done(.malformed),
                "malformed HTTP response '\(label)' must fail closed"
            )
        }

        let lfHeadWithCrlfInBody = Data("HTTP/1.1 200 OK\nContent-Length: 8\n\nab\r\n\r\ncd".utf8)
        XCTAssertEqual(
            MoonlightHttpFraming.reading(lfHeadWithCrlfInBody, closed: false),
            .done(MoonlightHttpReply(status: 200, body: "ab\r\n\r\ncd")),
            "LF-only head delimiter must win over a later CRLF blank line inside the body"
        )

        let matchingDuplicateCl = Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 5\r\n\r\nhello".utf8)
        XCTAssertEqual(
            MoonlightHttpFraming.reading(matchingDuplicateCl, closed: false),
            .done(MoonlightHttpReply(status: 200, body: "hello"))
        )
        let withTrailer = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nok\r\n0\r\nX-Check: 1\r\n\r\n".utf8)
        XCTAssertEqual(
            MoonlightHttpFraming.reading(withTrailer, closed: false),
            .done(MoonlightHttpReply(status: 200, body: "ok"))
        )
        XCTAssertEqual(
            MoonlightHttpFraming.reading(Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n".utf8), closed: false),
            .incomplete,
            "zero chunk waits for terminating blank line before completing"
        )
    }
}
