// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Exhaustive truth-table verification of `StreamCapabilityGate` across every
/// combination of local decoder flags (`deviceAv1`, `deviceHevc`, `deviceChroma444`)
/// and host capability reports (Satellite `ServerHostScreenCapabilities` and
/// Moonlight `MoonlightCodecSupport`) (`IOS-10`).
final class StreamCapabilityGateTruthTableTests: XCTestCase {
    private let hdrDisplay = ScreenDisplayMetrics(widthPx: 2732, heightPx: 2048, maxFps: 120, maxEdrHeadroom: 2.0)

    func testTruthTableWithoutHostCapabilities() {
        for av1 in [false, true] {
            for hevc in [false, true] {
                for chroma in [false, true] {
                    let gate = StreamCapabilityGate.resolve(
                        display: hdrDisplay,
                        deviceAv1: av1,
                        deviceHevc: hevc,
                        deviceChroma444: chroma
                    )
                    let expected444 = hevc && chroma
                    XCTAssertEqual(gate.supportsAv1, av1, "av1=\(av1) hevc=\(hevc) 444=\(chroma)")
                    XCTAssertEqual(gate.supportsHevc, hevc, "av1=\(av1) hevc=\(hevc) 444=\(chroma)")
                    XCTAssertEqual(gate.supportsChroma444, expected444, "av1=\(av1) hevc=\(hevc) 444=\(chroma)")
                    XCTAssertEqual(gate.allowedColorModes, expected444 ? [.yuv420, .yuv444] : [.yuv420])

                    let codecs = (av1 ? ["av1"] : []) + (hevc ? ["hevc"] : []) + ["h264"]
                    let deviceGate = StreamCapabilityGate.resolve(
                        display: hdrDisplay,
                        device: FakeHardwareCaps(codecs: codecs, av1: av1, chroma444: chroma)
                    )
                    XCTAssertEqual(deviceGate, gate, "device-port overload must match explicit flags")
                }
            }
        }
    }

    private static let satelliteHostCases: [(String, ServerHostScreenCapabilities, Bool)] = [
        ("hevc444 encoder", ServerHostScreenCapabilities(
            supported: true,
            encoders: [HostEncoderDescriptor(codec: "hevc", hdr10: true, chroma444: true)]
        ), true),
        ("hevc420 encoder only", ServerHostScreenCapabilities(
            supported: true,
            encoders: [HostEncoderDescriptor(codec: "hevc", hdr10: true, chroma444: false)]
        ), false),
        ("av1 444 without hevc 444", ServerHostScreenCapabilities(
            supported: true,
            encoders: [
                HostEncoderDescriptor(codec: "av1", hdr10: true, chroma444: true),
                HostEncoderDescriptor(codec: "hevc", hdr10: true, chroma444: false)
            ]
        ), false),
        ("av1 444 with Satellite rollup chroma444 true and hevc 420", ServerHostScreenCapabilities(
            supported: true,
            codecs: ["av1", "hevc", "h264"],
            encoders: [
                HostEncoderDescriptor(codec: "av1", hdr10: true, chroma444: true),
                HostEncoderDescriptor(codec: "hevc", hdr10: true, chroma444: false)
            ],
            chroma444: true
        ), false),
        ("h264 444 with Satellite rollup chroma444 true and hevc 420", ServerHostScreenCapabilities(
            supported: true,
            codecs: ["hevc", "h264"],
            encoders: [
                HostEncoderDescriptor(codec: "h264", hdr10: false, chroma444: true),
                HostEncoderDescriptor(codec: "hevc", hdr10: true, chroma444: false)
            ],
            chroma444: true
        ), false),
        ("top-level chroma444 with hevc", ServerHostScreenCapabilities(
            supported: true,
            codecs: ["hevc", "h264"],
            chroma444: true
        ), true),
        ("top-level chroma444 without hevc", ServerHostScreenCapabilities(
            supported: true,
            codecs: ["h264"],
            chroma444: true
        ), false)
    ]

    func testTruthTableWithSatelliteHostCapabilities() {
        for (label, host, hostSupportsHevc444) in Self.satelliteHostCases {
            for av1 in [false, true] {
                for hevc in [false, true] {
                    for chroma in [false, true] {
                        let gate = StreamCapabilityGate.resolve(
                            display: hdrDisplay,
                            hostScreen: host,
                            deviceAv1: av1,
                            deviceHevc: hevc,
                            deviceChroma444: chroma
                        )
                        let expected444 = hevc && chroma && hostSupportsHevc444
                        XCTAssertEqual(
                            gate.supportsChroma444,
                            expected444,
                            "\(label): av1=\(av1) hevc=\(hevc) 444=\(chroma)"
                        )
                    }
                }
            }
        }
    }

    func testTruthTableWithMoonlightCodecSupport() {
        let hosts: [(String, MoonlightCodecSupport, Bool)] = [
            ("empty", [], false),
            ("hevc 420 only", [.hevc], false),
            ("hevc RExt 8-bit 444", [.hevc, .hevcRext8Chroma444], true),
            ("hevc RExt 10-bit 444", [.hevcMain10, .hevcRext10Chroma444], true),
            ("av1 444 without hevc 444", [.hevc, .av1Main8, .av1High8Chroma444], false),
            ("h264 444 without hevc 444", [.h264, .h264High8Chroma444, .hevc], false),
            ("hevc 444 flag without hevc decode bit", [.hevcRext8Chroma444], false)
        ]

        for (label, ml, hostSupportsHevc444) in hosts {
            for av1 in [false, true] {
                for hevc in [false, true] {
                    for chroma in [false, true] {
                        let gate = StreamCapabilityGate.resolve(
                            display: hdrDisplay,
                            moonlightCodecSupport: ml,
                            deviceAv1: av1,
                            deviceHevc: hevc,
                            deviceChroma444: chroma
                        )
                        let expected444 = hevc && chroma && hostSupportsHevc444
                        XCTAssertEqual(
                            gate.supportsChroma444,
                            expected444,
                            "\(label): av1=\(av1) hevc=\(hevc) 444=\(chroma)"
                        )
                    }
                }
            }
        }
    }
}
