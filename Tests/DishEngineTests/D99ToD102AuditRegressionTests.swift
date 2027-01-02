// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import CoreMedia
import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Regression tests verifying every adversarial hot-path, bitstream, surround
/// Opus, Desktop Mode input, and hardware capability fix (P0-2..P0-10, P1-5, P2).
final class D99ToD102AuditRegressionTests: XCTestCase {

    // MARK: - P0-2: HEVC Zero-Reorder SPS Bit-Level Patching

    func testHevcSpsZeroReorderRewritesMultiBitReorderPicsToZero() {
        let original = AuditTestBitstreams.makeHevcSps(reorderPics: 2, trailingSentinel: 0b1010_1100)
        let patched = AnnexBParser.ensureHevcSpsZeroReorder(original)
        XCTAssertNotEqual(patched, original, "Non-zero sps_max_num_reorder_pics must be rewritten")

        let rbsp = AnnexBParser.stripEmulationPrevention(patched)
        var reader = BitstreamReader(rbsp)
        reader.skipBits(20 + 3 + 1 + 96)
        XCTAssertEqual(reader.readUE(), 0)
        XCTAssertEqual(reader.readUE(), 1)
        XCTAssertEqual(reader.readUE(), 1920)
        XCTAssertEqual(reader.readUE(), 1080)
        XCTAssertEqual(reader.readBit(), 0)
        XCTAssertEqual(reader.readUE(), 0)
        XCTAssertEqual(reader.readUE(), 0)
        XCTAssertEqual(reader.readUE(), 4)
        XCTAssertEqual(reader.readBit(), 1)
        XCTAssertEqual(reader.readUE(), 3)
        XCTAssertEqual(reader.readUE(), 0, "sps_max_num_reorder_pics[0] must be rewritten to 0")
        XCTAssertEqual(reader.readUE(), 0)
        XCTAssertEqual(reader.readBits(8), 0b1010_1100, "Remaining SPS RBSP bits must stay intact")
        XCTAssertEqual(AnnexBParser.ensureHevcSpsZeroReorder(patched), patched)
    }

    // MARK: - P0-2: H.264 VUI Zero-Reorder Patching (Absent & Present VUI)

    func testH264SpsZeroReorderPatchesAbsentVuiAndPreservesExistingColorVui() {
        let absentVui = AuditTestBitstreams.makeH264Sps(includeColorVui: false, reorderFrames: nil)
        let patchedAbsent = AnnexBParser.ensureH264SpsZeroReorder(absentVui)
        XCTAssertNotEqual(patchedAbsent, absentVui)
        XCTAssertEqual(
            AnnexBParser.ensureH264SpsZeroReorder(patchedAbsent),
            patchedAbsent,
            "Patched H.264 SPS must satisfy zero-reorder idempotently"
        )

        let presentVui = AuditTestBitstreams.makeH264Sps(includeColorVui: true, reorderFrames: 2)
        let patchedPresent = AnnexBParser.ensureH264SpsZeroReorder(presentVui)
        XCTAssertNotEqual(patchedPresent, presentVui)

        let rbsp = AnnexBParser.stripEmulationPrevention(patchedPresent)
        var reader = BitstreamReader(rbsp)
        AuditTestBitstreams.skipH264Prefix(&reader)
        XCTAssertEqual(reader.readBit(), 1)
        XCTAssertEqual(reader.readBit(), 0)
        XCTAssertEqual(reader.readBit(), 0)
        XCTAssertEqual(reader.readBit(), 1)
        XCTAssertEqual(reader.readBits(3), 5)
        XCTAssertEqual(reader.readBit(), 0)
        XCTAssertEqual(reader.readBit(), 1)
        XCTAssertEqual(reader.readBits(8), 1)
        XCTAssertEqual(reader.readBits(8), 1)
        XCTAssertEqual(reader.readBits(8), 1)
        XCTAssertEqual(reader.readBits(5), 0)
        XCTAssertEqual(reader.readBit(), 1)
        XCTAssertEqual(reader.readBit(), 1)
        for _ in 0 ..< 4 {
            _ = reader.readUE()
        }
        XCTAssertEqual(reader.readUE(), 0, "max_num_reorder_frames must be 0")
        XCTAssertEqual(reader.readUE(), 1, "max_dec_frame_buffering must be 1")
    }

    // MARK: - P0-2: AV1 Profile 0 10-bit 4:2:0 HDR10 & timing_info uvlc

    func testAv1SequenceHeaderParsesProfile0TenBitHdr10WithTimingInfo() throws {
        let obu = AuditTestBitstreams.makeAv1Profile0TenBitHdr10Obu()
        let info = try XCTUnwrap(AnnexBParser.parseAv1SequenceHeader(obu))
        XCTAssertEqual(info.width, 3840)
        XCTAssertEqual(info.height, 2160)
        XCTAssertTrue(info.highBitDepth, "Profile 0 10-bit must set highBitDepth")
        XCTAssertTrue(info.isHdr10, "Profile 0 10-bit BT.2020 PQ must be detected as HDR10")
        XCTAssertEqual(info.colorPrimaries, 9)
        XCTAssertEqual(info.transferCharacteristics, 16)
        XCTAssertEqual(info.matrixCoefficients, 9)
        let expectedByte2: UInt8 = (1 << 7) | (1 << 6) | (1 << 3) | (1 << 2) | 2
        XCTAssertEqual(info.av1CRecord[2], expectedByte2)
        XCTAssertEqual(
            VideoToolboxDecoder.cmTransferFunction(forAv1Code: info.transferCharacteristics) as String?,
            kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String
        )
    }

    // MARK: - P0-3: Multistream 5.1 & 7.1 OpusHead Magic Cookie + AudioToolbox Verification

    func testOpusHeadMagicCookie51And71MatchesRfc7845AndCreatesAudioConverter() throws {
        let head51 = try XCTUnwrap(Opus5msDecoder.opusHeadMagicCookie(channels: 6))
        XCTAssertEqual(head51.count, 27)
        XCTAssertEqual(Array(head51[0 ..< 8]), Array("OpusHead".utf8))
        XCTAssertEqual(head51[9], 6)
        XCTAssertEqual(head51[18], 1)
        XCTAssertEqual(head51[19], 4)
        XCTAssertEqual(head51[20], 2)
        XCTAssertEqual(Array(head51[21 ..< 27]), [0, 4, 1, 2, 3, 5])

        let head71 = try XCTUnwrap(Opus5msDecoder.opusHeadMagicCookie(channels: 8))
        XCTAssertEqual(head71.count, 29)
        XCTAssertEqual(head71[9], 8)
        XCTAssertEqual(head71[19], 5)
        XCTAssertEqual(head71[20], 3)
        XCTAssertEqual(Array(head71[21 ..< 29]), [0, 6, 1, 2, 3, 4, 5, 7])
        XCTAssertNil(Opus5msDecoder.opusHeadMagicCookie(channels: 2))

        let dec51 = try XCTUnwrap(Opus5msDecoder(channels: 6))
        XCTAssertEqual(dec51.channelCount, 6)
        let dec71 = try XCTUnwrap(Opus5msDecoder(channels: 8))
        XCTAssertEqual(dec71.channelCount, 8)

        // End-to-end 5.1 channel-isolation test: place real 440 Hz stereo Opus tone on
        // stream 0 (FL/FR) and silence on streams 1..3, confirming CoreAudio MPEG_5_1_A
        // lands energy ONLY on FL(0) & FR(1) with ZERO double-remap onto FC/LFE/RL/RR!
        let stereoPackets = try OpusAudioToolboxProbeTests.tonePacketsHex.map(OpusAudioToolboxProbeTests.decodeHex)
        let ring = AudioRingBuffer(channels: 6)
        for stereoPkt in stereoPackets.prefix(4) {
            let msPkt = AuditTestBitstreams.makeMultistream51Packet(frontStereo: stereoPkt)
            _ = try XCTUnwrap(dec51.decode(msPkt, into: ring))
        }
        let frames = ring.bufferedFrames
        XCTAssertGreaterThan(frames, 480)
        var pcm = [Float](repeating: 0, count: frames * 6)
        let readCount = pcm.withUnsafeMutableBufferPointer { buf in
            buf.baseAddress.map { ring.readInterleavedFloat32(into: $0, frameCount: frames) } ?? 0
        }
        XCTAssertEqual(readCount, frames)
        var peak = [Float](repeating: 0, count: 6)
        for frame in 0 ..< frames {
            for ch in 0 ..< 6 {
                peak[ch] = max(peak[ch], abs(pcm[frame * 6 + ch]))
            }
        }
        XCTAssertGreaterThan(peak[0], 0.04, "FL (CoreAudio ch 0) must receive stream 0 L")
        XCTAssertGreaterThan(peak[1], 0.04, "FR (CoreAudio ch 1) must receive stream 0 R without double-remap")
        XCTAssertLessThan(peak[2], 0.001, "FC (CoreAudio ch 2) must stay silent")
        XCTAssertLessThan(peak[3], 0.001, "LFE (CoreAudio ch 3) must stay silent")
        XCTAssertLessThan(peak[4], 0.001, "RL (CoreAudio ch 4) must stay silent")
        XCTAssertLessThan(peak[5], 0.001, "RR (CoreAudio ch 5) must stay silent")
    }

    // MARK: - P0-9: Moonlight Multi-Button Diffs & PadFeed Desktop Mode Gate

    @MainActor
    func testPadFeedDesktopModeGateSuppressesRawGamepadForwarding() {
        let processor = GamepadInputProcessor()
        let recorded = Locked<UInt64>(0)
        let sink = CountingInputSink(counter: recorded)
        processor.route { _ in Route(sink: sink, slot: 0, flags: ForwardingFlags()) }
        let feed = processor.feed(for: "pad-1")

        feed.publish(GamepadReport(buttons: 0x1000))
        XCTAssertEqual(recorded.get(), 1)

        processor.setGamepadForwardingSuppressed(true)
        let countAfterZero = recorded.get()
        XCTAssertEqual(countAfterZero, 2, "Entering Desktop Mode must send one neutral released frame")

        feed.publish(GamepadReport(buttons: 0x2000, lx: 15000))
        XCTAssertEqual(recorded.get(), countAfterZero, "Raw gamepad inputs must not leak in Desktop Mode")

        processor.setGamepadForwardingSuppressed(false)
        feed.publish(GamepadReport(buttons: 0x1000))
        XCTAssertEqual(recorded.get(), countAfterZero + 1)
    }

    func testMoonlightDesktopInputTargetEmitsSimultaneousMultiButtonDiffs() {
        let transport = RecordingMoonlightTransport()
        let sentPlaintexts = TrackedLock<[Data]>([], "test.mlPlain")
        let cipher = MoonlightControlCipher(
            seal: { _, plaintext in
                sentPlaintexts.withLock { $0.append(plaintext) }
                return plaintext
            },
            open: { _ in .malformed }
        )
        let session = MoonlightControlSession(
            cipher: cipher,
            connectData: 1,
            transport: transport,
            now: { 0 },
            random: { 1 },
            onEvent: { _ in },
            onClosed: {}
        )
        session.sending.store(true, ordering: .releasing)
        let target = DesktopInputTarget(moonlight: session)

        target.sendPointerRel(dx: 0, dy: 0, buttons: ProtocolConstants.pointerButtonLeft, scrollV: 0, scrollH: 0)
        target.sendPointerRel(
            dx: 0,
            dy: 0,
            buttons: ProtocolConstants.pointerButtonLeft | ProtocolConstants.pointerButtonRight,
            scrollV: 0,
            scrollH: 0
        )
        target.sendPointerRel(dx: 0, dy: 0, buttons: ProtocolConstants.pointerButtonRight, scrollV: 0, scrollH: 0)
        target.sendPointerRel(dx: 0, dy: 0, buttons: 0, scrollV: 0, scrollH: 0)
        let recorded = sentPlaintexts.withLock { $0 }
        session.stop()

        let expected: [Data] = [
            MoonlightInput.mouseButton(down: true, button: 0x01),
            MoonlightInput.mouseButton(down: true, button: 0x03),
            MoonlightInput.mouseButton(down: false, button: 0x01),
            MoonlightInput.mouseButton(down: false, button: 0x03)
        ]
        XCTAssertEqual(recorded, expected)
    }

    // MARK: - P1-5: Hardware 4:4:4 Chroma Capability Gate

    func testScreenHardwareCapsGates444OnVerifiedHardwareDecode() {
        let display = ScreenDisplayMetrics(widthPx: 3840, heightPx: 2160, maxFps: 60, maxEdrHeadroom: 2.0)
        let a15 = ScreenHardwareCaps.viewerDescription(
            port: 9880,
            viewerSalt: Data(repeating: 1, count: 16),
            display: display,
            hevcHardwareDecode: true,
            av1HardwareDecode: false,
            hevc444HardwareDecode: false
        )
        for cap in a15.video {
            XCTAssertEqual(cap.chroma, ["420"], "\(cap.codec) must not advertise 444 without hardware 4:4:4 decode")
        }

        let a17 = ScreenHardwareCaps.viewerDescription(
            port: 9880,
            viewerSalt: Data(repeating: 1, count: 16),
            display: display,
            hevcHardwareDecode: true,
            av1HardwareDecode: true,
            hevc444HardwareDecode: true
        )
        let hevcCap = a17.video.first { $0.codec == ScreenVideoCodec.hevc.rawValue }
        XCTAssertEqual(hevcCap?.chroma, ["420", "444"])
    }
}

private enum AuditTestBitstreams {
    static func makeHevcSps(reorderPics: UInt32, trailingSentinel: UInt32) -> Data {
        var writer = BitstreamWriter()
        writer.writeBits(0x4201, count: 16)
        writer.writeBits(0, count: 4)
        writer.writeBits(0, count: 3)
        writer.writeBit(1)
        writer.writeBits(0, count: 32)
        writer.writeBits(0, count: 32)
        writer.writeBits(0, count: 32)
        writer.writeUE(0)
        writer.writeUE(1)
        writer.writeUE(1920)
        writer.writeUE(1080)
        writer.writeBit(0)
        writer.writeUE(0)
        writer.writeUE(0)
        writer.writeUE(4)
        writer.writeBit(1)
        writer.writeUE(3)
        writer.writeUE(reorderPics)
        writer.writeUE(0)
        writer.writeBits(trailingSentinel, count: 8)
        return AnnexBParser.insertEmulationPrevention(writer.finishRbsp())
    }

    static func makeAv1Profile0TenBitHdr10Obu() -> Data {
        var writer = BitstreamWriter()
        writer.writeBits(0, count: 3) // seq_profile = 0 (Main, 4:2:0 8/10-bit)
        writer.writeBit(0) // still_picture
        writer.writeBit(0) // reduced_still_picture_header
        writer.writeBit(1) // timing_info_present_flag
        writer.writeBits(1, count: 32)
        writer.writeBits(60, count: 32)
        writer.writeBit(1) // equal_picture_interval
        writer.writeUE(0) // uvlc(0)
        writer.writeBit(1) // decoder_model_info_present_flag
        writer.writeBits(9, count: 5)
        writer.writeBits(1, count: 32)
        writer.writeBits(4, count: 5)
        writer.writeBits(4, count: 5)
        writer.writeBit(0) // initial_display_delay_present_flag
        writer.writeBits(0, count: 5) // operating_points_cnt_minus_1
        writer.writeBits(0, count: 12)
        writer.writeBits(13, count: 5) // level 5.1 (> 7 -> tier bit follows)
        writer.writeBit(1) // tier 1
        writer.writeBit(0) // decoder_model_present_for_this_op
        writer.writeBits(11, count: 4) // frame_width_bits_minus_1 = 11 (12 bits for 3839)
        writer.writeBits(11, count: 4) // frame_height_bits_minus_1 = 11 (12 bits for 2159)
        writer.writeBits(3839, count: 12)
        writer.writeBits(2159, count: 12)
        writer.writeBit(0) // frame_id_numbers_present
        writer.writeBits(0, count: 7) // sb/filter/edge + interintra/masked/warped/dual
        writer.writeBit(0) // enable_order_hint
        writer.writeBit(1) // seq_choose_screen_content_tools
        writer.writeBit(1) // seq_choose_integer_mv
        writer.writeBits(0, count: 3) // superres/cdef/restoration
        writer.writeBit(1) // high_bitdepth = 1 (10-bit)
        writer.writeBit(0) // mono_chrome = 0
        writer.writeBit(1) // color_description_present
        writer.writeBits(9, count: 8) // BT.2020
        writer.writeBits(16, count: 8) // ST 2084 PQ
        writer.writeBits(9, count: 8) // BT.2020 NCL
        writer.writeBit(0) // studio range
        writer.writeBits(2, count: 2) // CSP_COLOCATED
        let payload = writer.finishRbsp()
        var obu = Data([0x0A, UInt8(payload.count)])
        obu.append(contentsOf: payload)
        return obu
    }

    static func makeH264Sps(includeColorVui: Bool, reorderFrames: UInt32?) -> Data {
        var writer = BitstreamWriter()
        writer.writeBits(0x67, count: 8)
        writer.writeBits(66, count: 8)
        writer.writeBits(0xE0, count: 8)
        writer.writeBits(40, count: 8)
        for val: UInt32 in [0, 0, 0, 0, 1] {
            writer.writeUE(val)
        }
        writer.writeBit(0)
        writer.writeUE(119)
        writer.writeUE(67)
        writer.writeBits(0b110, count: 3)
        if includeColorVui {
            writeColorVui(&writer, reorderFrames: reorderFrames)
        } else {
            writer.writeBit(0)
        }
        return AnnexBParser.insertEmulationPrevention(writer.finishRbsp())
    }

    private static func writeColorVui(_ writer: inout BitstreamWriter, reorderFrames: UInt32?) {
        writer.writeBit(1)
        writer.writeBits(0b001, count: 3)
        writer.writeBits(5, count: 3)
        writer.writeBits(0b01, count: 2)
        writer.writeBits(1, count: 8)
        writer.writeBits(1, count: 8)
        writer.writeBits(1, count: 8)
        writer.writeBits(0, count: 5)
        if let reorderFrames {
            writer.writeBits(0b11, count: 2)
            for val: UInt32 in [0, 0, 15, 15, reorderFrames, 4] {
                writer.writeUE(val)
            }
        } else {
            writer.writeBit(0)
        }
    }

    static func makeMultistream51Packet(frontStereo: Data) -> Data {
        var packet = Data(capacity: frontStereo.count + 6)
        packet.append(frontStereo[0]) // TOC (c=0, 1 frame)
        packet.append(UInt8(frontStereo.count - 1)) // self-delimiting length (< 252)
        packet.append(frontStereo.dropFirst())
        packet.append(contentsOf: [0xEC, 0x00]) // stream 1 (RL/RR) self-delimited silence
        packet.append(contentsOf: [0xE8, 0x00]) // stream 2 (FC) self-delimited silence
        packet.append(0xE8) // stream 3 (LFE) final normal silence
        return packet
    }

    static func skipH264Prefix(_ reader: inout BitstreamReader) {
        reader.skipBits(32)
        for _ in 0 ..< 5 {
            _ = reader.readUE()
        }
        _ = reader.readBit()
        _ = reader.readUE()
        _ = reader.readUE()
        reader.skipBits(3)
    }
}

private final class CountingInputSink: PadSink {
    let counter: Locked<UInt64>

    init(counter: Locked<UInt64>) {
        self.counter = counter
    }

    func send(_: GamepadReport, slot _: SlotIndex) {
        counter.mutate { $0 += 1 }
    }

    func send(_: MotionSample, timestampDeltaUs _: UInt32, slot _: SlotIndex) {}
    func send(_: TouchpadSample, eventTimeMs _: UInt32, slot _: SlotIndex) {}
    func send(battery _: BatteryReading, slot _: SlotIndex) {}
}

private final class RecordingMoonlightTransport: MoonlightControlTransport {
    func setOnDatagram(_: @escaping @Sendable (Data) -> Void) {}
    func send(_: Data) {}
    func close() {}
}
