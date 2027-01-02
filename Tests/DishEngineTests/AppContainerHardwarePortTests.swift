// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// The root hands the stream settings and the screen the hardware answers of
/// its seams: what a test says the device can do is what they hear.
@MainActor
final class AppContainerHardwarePortTests: XCTestCase {

    private func makeContainer(
        hardware: FakeHardwareCaps,
        audio: FakeAudioOutput = FakeAudioOutput(channels: 2, deviceName: "")
    ) throws -> AppContainer {
        try makeIsolatedContainer(
            defaults: TestDefaults.fresh(self),
            seams: AppContainerSeams(hardwareCaps: hardware, audioOutput: audio)
        )
    }

    func testTheCapabilityGateFollowsTheDecodersOfTheSeamsDevice() throws {
        let every = try makeContainer(hardware: FakeHardwareCaps(codecs: ["av1", "hevc", "h264"], av1: true, chroma444: true))
        let all = every.settingsStore.streamCapabilityGate(for: nil)
        XCTAssertEqual([all.supportsAv1, all.supportsHevc, all.supportsChroma444], [true, true, true])

        let none = try makeContainer(hardware: FakeHardwareCaps(codecs: ["h264"], av1: false, chroma444: false))
        let plain = none.settingsStore.streamCapabilityGate(for: nil)
        XCTAssertEqual([plain.supportsAv1, plain.supportsHevc, plain.supportsChroma444], [false, false, false])
    }

    func testFourFourFourIsOfferedOnHevcOnlyDevicesWithoutAv1() throws {
        let hevcOnly = try makeContainer(hardware: FakeHardwareCaps(codecs: ["hevc", "h264"], av1: false, chroma444: true))
        let gate = hevcOnly.settingsStore.streamCapabilityGate(for: nil)
        XCTAssertFalse(gate.supportsAv1)
        XCTAssertTrue(gate.supportsHevc)
        XCTAssertTrue(gate.supportsChroma444, "M1/M2 iPads with HEVC 4:4:4 and no AV1 must be offered 4:4:4")

        let h264Only = try makeContainer(hardware: FakeHardwareCaps(codecs: ["h264"], av1: false, chroma444: true))
        let h264Gate = h264Only.settingsStore.streamCapabilityGate(for: nil)
        XCTAssertFalse(h264Gate.supportsHevc)
        XCTAssertFalse(h264Gate.supportsChroma444, "4:4:4 requires HEVC hardware decode")
    }

    func testTheScreenHearsTheSeamsSoundOutputAndDecoders() throws {
        let container = try makeContainer(
            hardware: FakeHardwareCaps(codecs: ["hevc", "h264"], chroma444: false),
            audio: FakeAudioOutput(channels: 6, deviceName: "Living Room AVR")
        )
        XCTAssertEqual(container.screen.audioRoute.maxOutputChannels, 6)
        XCTAssertEqual(container.screen.audioRoute.outputDeviceName, "Living Room AVR")
        XCTAssertEqual(container.screen.reconfigurator.supportedVideoCodecs, ["hevc", "h264"])
    }
}
