// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AVFoundation
import DishCore
import XCTest
@testable import DishEngine

final class ScreenAudioRouteRecoveryTests: XCTestCase {

    func testIosRouteClassifierSplitsHeadphonePrivacyFromHdmiAndNewDevice() {
        let oldUnavailable = AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        let newAvailable = AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue

        XCTAssertEqual(
            ScreenAudioPlayer.classifyRouteChange(
                isTvOS: false,
                reasonRaw: oldUnavailable,
                previousOutputPortTypes: ["BluetoothA2DPOutput"],
                currentOutputPortTypes: ["Speaker"]
            ),
            .stopForPersonalHeadphonePrivacy
        )
        XCTAssertEqual(
            ScreenAudioPlayer.classifyRouteChange(
                isTvOS: false,
                reasonRaw: oldUnavailable,
                previousOutputPortTypes: ["HDMI"],
                currentOutputPortTypes: ["AirPlay"]
            ),
            .recoverOutput
        )
        XCTAssertEqual(
            ScreenAudioPlayer.classifyRouteChange(
                isTvOS: false,
                reasonRaw: newAvailable,
                previousOutputPortTypes: ["Speaker"],
                currentOutputPortTypes: ["BluetoothA2DPOutput"]
            ),
            .recoverOutput
        )
    }

    func testTvOsRouteClassifierAlwaysRecoversOnOldDeviceAndConfigChange() {
        let oldUnavailable = AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        let routeConfig = AVAudioSession.RouteChangeReason.routeConfigurationChange.rawValue

        XCTAssertEqual(
            ScreenAudioPlayer.classifyRouteChange(
                isTvOS: true,
                reasonRaw: oldUnavailable,
                previousOutputPortTypes: ["BluetoothA2DPOutput"],
                currentOutputPortTypes: ["HDMI"]
            ),
            .recoverOutput
        )
        XCTAssertEqual(
            ScreenAudioPlayer.classifyRouteChange(
                isTvOS: true,
                reasonRaw: routeConfig,
                previousOutputPortTypes: ["HDMI"],
                currentOutputPortTypes: ["HDMI"]
            ),
            .recoverOutput
        )
    }

    func testLockFreeAudioRingLocalMuteDrainsRingWhileZeroingOutputSamples() {
        let ring = AudioRingBuffer(frameCapacity: 1024, channels: 2, driftResamplingEnabled: false)
        let input = [Float](repeating: 0.75, count: 256 * 2)
        input.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                _ = ring.writeInterleavedFloat32(base, frameCount: 256)
            }
        }
        XCTAssertEqual(ring.bufferedFrames, 256)

        ring.setLocalMuted(true)
        XCTAssertTrue(ring.isLocalMuted)

        var output = [Float](repeating: 0.5, count: 128 * 2)
        output.withUnsafeMutableBufferPointer { ptr in
            if let base = ptr.baseAddress {
                _ = ring.readInterleavedFloat32(into: base, frameCount: 128)
            }
        }
        XCTAssertTrue(output.allSatisfy { $0 == 0.0 }, "Locally muted audio ring must emit exact silence")
        XCTAssertEqual(ring.bufferedFrames, 128, "Ring must keep draining so latency stays locked when unmuted")

        ring.setLocalMuted(false)
        output.withUnsafeMutableBufferPointer { ptr in
            if let base = ptr.baseAddress {
                _ = ring.readInterleavedFloat32(into: base, frameCount: 128)
            }
        }
        XCTAssertTrue(output.allSatisfy { abs($0 - 0.75) < 1e-5 }, "Unmuting immediately restores buffered audio")
    }

    func testPairingClientClassifies429PinBurnedWithRetryAfter() {
        var burned = PairResponse()
        burned.httpStatus = 429
        burned.reachable = true
        burned.error = ProtocolConstants.pairErrorPinBurned
        burned.pinBurned = true
        burned.retryAfterSec = 18

        XCTAssertEqual(PairingClient.classify(burned), .pinBurned(retryAfterSec: 18))
    }
}
