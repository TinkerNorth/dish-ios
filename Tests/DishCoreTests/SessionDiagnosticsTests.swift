// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishCore

/// Every answer the ack gives has an Unknown, because a session is live
/// before its first enriched ack.
final class SessionDiagnosticsTests: XCTestCase {

    func testTheEpochAgreesOnlyWhenTheHostSaysWhatWeApplied() {
        XCTAssertEqual(epochAgreement(hostEpoch: nil, appliedEpoch: 3), .unknown)
        XCTAssertEqual(epochAgreement(hostEpoch: 3, appliedEpoch: 3), .inStep)
        XCTAssertEqual(epochAgreement(hostEpoch: 4, appliedEpoch: 3), .diverged)
    }

    func testTheBitmapAgreesOnlyWhenItMatchesTheConfirmedSet() {
        XCTAssertEqual(bitmapAgreement(hostBitmap: nil, confirmedBitmap: 0b1), .unknown)
        XCTAssertEqual(bitmapAgreement(hostBitmap: 0b1, confirmedBitmap: 0b1), .inStep)
        XCTAssertEqual(bitmapAgreement(hostBitmap: 0b11, confirmedBitmap: 0b1), .diverged)
    }

    func testTheBitmapNamesItsIndicesLowestFirstAndInsideSixteen() {
        XCTAssertEqual(bitmapIndices(0), [])
        XCTAssertEqual(bitmapIndices(0b1000_0000_0000_0101), [0, 2, 15])
        XCTAssertTrue(bitmapHasIndex(0b100, 2))
        XCTAssertFalse(bitmapHasIndex(0b100, 1))
        XCTAssertFalse(bitmapHasIndex(0xFFFF, 16), "past the wire's width is never set")
        XCTAssertFalse(bitmapHasIndex(0xFFFF, -1))
    }

    func testStreamingReadsTheIndexOutOfTheHostsBitmap() {
        XCTAssertEqual(streamingOf(hostBitmap: nil, controllerIndex: 0), .unknown)
        XCTAssertEqual(streamingOf(hostBitmap: 0b1, controllerIndex: 0), .yes)
        XCTAssertEqual(streamingOf(hostBitmap: 0b1, controllerIndex: 1), .no)
    }

    func testHostBackendAndUnavailableHelperCoverFullTruthTable() {
        struct Case {
            let caps: Bool?
            let ack: Bool?
            let active: Int?
            let backend: HostBackend
            let unavailable: Bool
            let label: String
        }
        let cases: [Case] = [
            Case(caps: true, ack: false, active: 0, backend: .idle, unavailable: false, label: "healthy idle"),
            Case(caps: true, ack: true, active: 1, backend: .available, unavailable: false, label: "healthy active"),
            Case(caps: true, ack: true, active: 0, backend: .available, unavailable: false, label: "bus open with zero count"),
            Case(caps: false, ack: false, active: 0, backend: .unavailable, unavailable: true, label: "missing driver idle"),
            Case(caps: false, ack: nil, active: nil, backend: .unavailable, unavailable: true, label: "missing driver pre-ack"),
            Case(caps: false, ack: true, active: 1, backend: .unavailable, unavailable: true, label: "capabilities unavailable wins"),
            Case(caps: true, ack: false, active: 1, backend: .unavailable, unavailable: true, label: "live bus crash"),
            Case(caps: nil, ack: false, active: 2, backend: .unavailable, unavailable: true, label: "legacy live bus crash"),
            Case(caps: nil, ack: false, active: 0, backend: .idle, unavailable: false, label: "legacy healthy idle"),
            Case(caps: nil, ack: true, active: 1, backend: .available, unavailable: false, label: "legacy healthy active"),
            Case(caps: true, ack: nil, active: nil, backend: .unknown, unavailable: false, label: "pre-ack healthy"),
            Case(caps: nil, ack: nil, active: nil, backend: .unknown, unavailable: false, label: "pre-ack legacy"),
            Case(caps: nil, ack: false, active: nil, backend: .idle, unavailable: false, label: "ack false without count")
        ]
        for row in cases {
            XCTAssertEqual(
                hostBackendOf(
                    ackBackendAvailable: row.ack,
                    activeControllers: row.active,
                    capabilitiesBackendAvailable: row.caps
                ),
                row.backend,
                row.label
            )
            XCTAssertEqual(
                isSatelliteBackendUnavailable(
                    capabilitiesBackendAvailable: row.caps,
                    ackBackendAvailable: row.ack,
                    ackActiveControllers: row.active
                ),
                row.unavailable,
                row.label
            )
        }
        XCTAssertEqual(hostBackendOf(ackBackendAvailable: false, activeControllers: 0), .idle)
    }

    func testTheAdvertisedCapsComeBackInWireBitOrder() {
        XCTAssertEqual(advertisedCaps(0), [])
        let word = ProtocolConstants.capRumble | ProtocolConstants.capMotion | ProtocolConstants.capPlayerLeds | ProtocolConstants
            .capHapticAudio | ProtocolConstants.capExtendedButtons
        XCTAssertEqual(advertisedCaps(word), [.rumble, .motion, .playerLeds, .hapticAudio, .extendedButtons])
        XCTAssertEqual(advertisedCaps(0xFFFF), WireCap.allCases, "every bit the wire names, nothing else")
    }

    func testEveryWireCapHasItsOwnBit() {
        let bits = WireCap.allCases.map(wireCapBit)
        XCTAssertEqual(Set(bits).count, bits.count)
        XCTAssertEqual(bits, bits.sorted(), "declaration order is wire-bit order")
    }
}
