// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Verifies Round-3 surround channel scatter maps, RFC 7845 Vorbis PCM16 remapping,
/// ITU-R BS.775 fold-down math, `AUDIO_FLAG_CH_*` bitfields, and `EndReason.adminStopped = 14`.
final class AudioChannelLayoutMathTests: XCTestCase {

    func testOpus71ScatterMapPlacesSideBeforeRearForMpeg71C() {
        let map71 = AudioChannelLayoutMath.opusMultistreamScatterMap(channels: 8)
        XCTAssertEqual(map71.count, 5)
        // Stream 0: FL(0), FR(1)
        XCTAssertEqual(map71[0], OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 0, rightOutputIndex: 1))
        // Stream 1: SL(4), SR(5) — MUST precede RL/RR in MPEG_7_1_C
        XCTAssertEqual(map71[1], OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 4, rightOutputIndex: 5))
        // Stream 2: RL(6), RR(7)
        XCTAssertEqual(map71[2], OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 6, rightOutputIndex: 7))
        // Stream 3: FC(2), Stream 4: LFE(3)
        XCTAssertEqual(map71[3], OpusMultistreamScatterEntry(streamChannels: 1, leftOutputIndex: 2, rightOutputIndex: -1))
        XCTAssertEqual(map71[4], OpusMultistreamScatterEntry(streamChannels: 1, leftOutputIndex: 3, rightOutputIndex: -1))

        let map51 = AudioChannelLayoutMath.opusMultistreamScatterMap(channels: 6)
        XCTAssertEqual(map51.count, 4)
        XCTAssertEqual(map51[1], OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 4, rightOutputIndex: 5))
    }

    func testRemapVorbisToCoreAudioPlacesEveryImpulseExactly() {
        // 5.1 Vorbis: [FL=1, FC=2, FR=3, RL=4, RR=5, LFE=6] -> MPEG_5_1_A: [FL=1, FR=3, FC=2, LFE=6, RL=4, RR=5]
        var buf51: [Float] = [1, 2, 3, 4, 5, 6]
        buf51.withUnsafeMutableBufferPointer { ptr in
            if let base = ptr.baseAddress {
                AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(base, frameCount: 1, channels: 6)
            }
        }
        XCTAssertEqual(buf51, [1, 3, 2, 6, 4, 5])

        // 7.1 Vorbis: [FL=1, FC=2, FR=3, SL=4, SR=5, RL=6, RR=7, LFE=8] -> MPEG_7_1_C: [1, 3, 2, 8, 4, 5, 6, 7]
        var buf71: [Float] = [1, 2, 3, 4, 5, 6, 7, 8]
        buf71.withUnsafeMutableBufferPointer { ptr in
            if let base = ptr.baseAddress {
                AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(base, frameCount: 1, channels: 8)
            }
        }
        XCTAssertEqual(buf71, [1, 3, 2, 8, 4, 5, 6, 7])
    }

    func testFoldDownBS775EightToSixAndStereoMatchesSpecWithClamping() throws {
        // MPEG_7_1_C: [FL=0.1, FR=0.2, FC=0.3, LFE=0.4, SL=0.5, SR=0.6, RL=0.2, RR=0.9]
        let src71: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.2, 0.9]
        var dst51 = [Float](repeating: 0, count: 6)
        let ok86 = try src71.withUnsafeBufferPointer { srcBuf in
            try dst51.withUnsafeMutableBufferPointer { dstBuf in
                let srcBase = try XCTUnwrap(srcBuf.baseAddress)
                let dstBase = try XCTUnwrap(dstBuf.baseAddress)
                return AudioChannelLayoutMath.foldDownBS775(
                    src: srcBase,
                    dst: dstBase,
                    frameCount: 1,
                    inputChannels: 8,
                    outputChannels: 6
                )
            }
        }
        XCTAssertTrue(ok86)
        XCTAssertEqual(dst51[0], 0.1, accuracy: 1e-5)
        XCTAssertEqual(dst51[1], 0.2, accuracy: 1e-5)
        XCTAssertEqual(dst51[2], 0.3, accuracy: 1e-5)
        XCTAssertEqual(dst51[3], 0.4, accuracy: 1e-5)
        XCTAssertEqual(dst51[4], 0.2 + AudioChannelLayoutMath.bs775Coefficient * 0.5, accuracy: 1e-5)
        XCTAssertEqual(dst51[5], 1.0, accuracy: 1e-5, "RR' = 0.9 + 0.707*0.6 must clamp to 1.0")

        var dstStereo = [Float](repeating: 0, count: 2)
        let src51: [Float] = [0.2, 0.1, 0.4, 0.5, 0.2, 0.3]
        let ok62 = try src51.withUnsafeBufferPointer { srcBuf in
            try dstStereo.withUnsafeMutableBufferPointer { dstBuf in
                let srcBase = try XCTUnwrap(srcBuf.baseAddress)
                let dstBase = try XCTUnwrap(dstBuf.baseAddress)
                return AudioChannelLayoutMath.foldDownBS775(
                    src: srcBase,
                    dst: dstBase,
                    frameCount: 1,
                    inputChannels: 6,
                    outputChannels: 2
                )
            }
        }
        XCTAssertTrue(ok62)
        let coeff = AudioChannelLayoutMath.bs775Coefficient
        XCTAssertEqual(dstStereo[0], 0.2 + coeff * 0.4 + coeff * 0.2, accuracy: 1e-5)
        XCTAssertEqual(dstStereo[1], 0.1 + coeff * 0.4 + coeff * 0.3, accuracy: 1e-5)
    }

    func testMediaFlagsAudioChannelBitsAndAdminStoppedEndReasonMatchWireContract() {
        XCTAssertNil(ScreenWire.audioChannels(fromFlags: MediaFlags.audioChannelUnspecified))
        XCTAssertEqual(ScreenWire.audioChannels(fromFlags: MediaFlags.audioChannelStereo), 2)
        XCTAssertEqual(ScreenWire.audioChannels(fromFlags: MediaFlags.audioChannelSurround51), 6)
        XCTAssertEqual(ScreenWire.audioChannels(fromFlags: MediaFlags.audioChannelSurround71), 8)
        XCTAssertEqual(ScreenWire.audioChannelFlags(for: 2), 0x04)
        XCTAssertEqual(ScreenWire.audioChannelFlags(for: 6), 0x08)
        XCTAssertEqual(ScreenWire.audioChannelFlags(for: 8), 0x0C)
        XCTAssertEqual(ScreenWire.audioChannelFlags(for: 0), 0x00)
        XCTAssertEqual(ScreenEndReason.adminStopped.rawValue, 14)
    }
}
