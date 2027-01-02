// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import DishCore

/// Regression coverage for Commit 6 (`C2`) parser hardening: strict RFC 4291
/// IPv6 validation, `endpointURL` smuggling rejection, strict MAC regex,
/// Foundation 64-column PEM encoding, and `MoonlightVendorClassifier.webUiUrl`.
final class ParserHardeningTests: XCTestCase {

    func testParseHostAddressRejectsMalformedIPv6LiteralsAndAcceptsValidOnes() {
        let valid = [
            "[::1]",
            "[fe80::1]:9443",
            "[2001:db8:85a3::8a2e:370:7334]",
            "[2001:0db8:0000:0000:0000:ff00:0042:8329]",
            "[::ffff:192.168.1.10]:47989"
        ]
        for input in valid {
            if case .invalid = parseHostAddress(input) {
                XCTFail("expected valid IPv6 address: \(input)")
            }
        }

        let invalid = [
            "[1::2::3]",
            "[:]",
            "[123456789:1]",
            "[::1::2]",
            "[1:2:3:4:5:6:7:8:9]",
            "[:1:2:3:4:5:6:7]",
            "[1:2:3:4:5:6:7:]",
            "[::ffff:999.1.1.1]"
        ]
        for input in invalid {
            XCTAssertEqual(parseHostAddress(input), .invalid(.invalidHost), "must reject malformed IPv6: \(input)")
        }
    }

    func testEndpointURLBuildsIPv4IPv6AndRejectsHostSmuggling() {
        XCTAssertEqual(
            endpointURL(scheme: "https", host: "192.168.1.5", port: 9443, path: "/api/pair")?.absoluteString,
            "https://192.168.1.5:9443/api/pair"
        )
        XCTAssertEqual(
            endpointURL(scheme: "https", host: "fe80::1", port: 9443, path: "/api/pair")?.absoluteString,
            "https://[fe80::1]:9443/api/pair"
        )
        XCTAssertEqual(
            endpointURL(
                scheme: "https",
                host: "192.168.1.5",
                port: 9443,
                percentEncodedPathAndQuery: "/api/screen/apps/app%201/art?kind=cover"
            )?.absoluteString,
            "https://192.168.1.5:9443/api/screen/apps/app%201/art?kind=cover"
        )
        XCTAssertNil(endpointURL(scheme: "https", host: "evil.com@192.168.1.5", port: 9443, path: "/api/pair"))
        XCTAssertNil(endpointURL(scheme: "https", host: "192.168.1.5/evil", port: 9443, path: "/api/pair"))
        XCTAssertNil(endpointURL(scheme: "https", host: "192.168.1.5?x=1", port: 9443, path: "/api/pair"))
        XCTAssertNil(endpointURL(scheme: "https", host: "192.168.1.5#frag", port: 9443, path: "/api/pair"))
        XCTAssertNil(endpointURL(scheme: "https", host: "1::2::3", port: 9443, path: "/api/pair"))
        XCTAssertNil(endpointURL(scheme: "https", host: "192.168.1.5", port: 0, path: "/api/pair"))
        XCTAssertNil(MoonlightVendorClassifier.webUiUrl(for: "evil@192.168.1.5", kind: .apollo))
        XCTAssertEqual(
            MoonlightVendorClassifier.webUiUrl(for: "fe80::1", kind: .apollo)?.absoluteString,
            "https://[fe80::1]:47990"
        )
    }

    func testNormalizeMacAddressRejectsMixedSeparatorsAndTrailingGarbage() {
        XCTAssertEqual(normalizeMacAddress("aa:bb:cc:dd:ee:ff"), "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(normalizeMacAddress("aa-bb-cc-dd-ee-ff"), "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(normalizeMacAddress("aabbccddeeff"), "AA:BB:CC:DD:EE:FF")
        XCTAssertNil(normalizeMacAddress("aa:bb-cc:dd:ee:ff"))
        XCTAssertNil(normalizeMacAddress("xx:aa:bb:cc:dd:ee:ff"))
        XCTAssertNil(normalizeMacAddress("aa:bb:cc:dd:ee:ff!"))
        XCTAssertNil(normalizeMacAddress("00:00:00:00:00:00"))
        XCTAssertNil(normalizeMacAddress("ff:ff:ff:ff:ff:ff"))
    }

    func testPemFromDerUsesSixtyFourColumnLineFeedLinesAndRoundTrips() {
        let der = Data((0 ..< 100).map { UInt8($0) })
        let pem = MoonlightCertificate.pem(fromDer: der)
        XCTAssertFalse(pem.contains("\r"), "PEM must use LF line endings")
        let lines = pem.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(lines.first, "-----BEGIN CERTIFICATE-----")
        XCTAssertEqual(lines.dropLast().last, "-----END CERTIFICATE-----")
        let bodyLines = lines.dropFirst().dropLast(2)
        XCTAssertTrue(bodyLines.allSatisfy { $0.count <= 64 })
        XCTAssertEqual(bodyLines.first?.count, 64)
        XCTAssertEqual(MoonlightCertificate.der(fromPem: pem), der)
        XCTAssertEqual(MoonlightCertificate.pem(fromDer: Data()), "-----BEGIN CERTIFICATE-----\n-----END CERTIFICATE-----\n")
    }
}
