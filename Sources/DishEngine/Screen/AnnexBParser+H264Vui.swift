// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// H.264 SPS VUI zero-reorder validator and bit-level patcher (`D-99` / P0-2).
/// Handles both absent VUI (`vui_parameters_present_flag == 0`) and present VUI
/// (`vui_parameters_present_flag == 1`, preserving all color/timing/HRD fields
/// verbatim while enforcing `bitstream_restriction_flag = 1`,
/// `max_num_reorder_frames = 0`, `max_dec_frame_buffering = 1`).
extension AnnexBParser {

    private static let h264HighProfiles: Set<UInt32> = [
        44, 83, 86, 100, 110, 118, 122, 128, 134, 135, 138, 139, 244
    ]

    package static func ensureH264SpsZeroReorder(_ sps: Data) -> Data {
        let rbsp = stripEmulationPrevention(sps)
        guard rbsp.count >= 5, (rbsp[0] & 0x1F) == 7, let stopBit = findRbspStopBit(in: rbsp) else { return sps }
        var reader = BitstreamReader(rbsp)
        guard skipH264SpsBeforeVui(&reader) else { return sps }
        let vuiFlagPos = reader.bitPosition
        guard let vuiPresent = reader.readBit() else { return sps }

        if vuiPresent == 0 {
            return patchAbsentH264Vui(rbsp: rbsp, vuiFlagPos: vuiFlagPos)
        }
        return patchPresentH264Vui(rbsp: rbsp, reader: &reader, stopBit: stopBit) ?? sps
    }

    private static func patchAbsentH264Vui(rbsp: [UInt8], vuiFlagPos: Int) -> Data {
        var writer = BitstreamWriter()
        writer.copyBits(from: rbsp, range: 0 ..< vuiFlagPos)
        writer.writeBit(1) // vui_parameters_present_flag = 1
        // 8 optional VUI flags = 0 (aspect, overscan, video_signal, chroma_loc, timing, nal_hrd, vcl_hrd, pic_struct)
        writer.writeBits(0, count: 8)
        writeBitstreamRestrictionZeroReorder(&writer)
        return insertEmulationPrevention(writer.finishRbsp())
    }

    private static func patchPresentH264Vui(rbsp: [UInt8], reader: inout BitstreamReader, stopBit: Int) -> Data? {
        guard skipH264VuiPrefix(&reader) else { return nil }
        let bsrFlagPos = reader.bitPosition
        guard let bsrPresent = reader.readBit() else { return nil }
        if bsrPresent == 0 {
            var writer = BitstreamWriter()
            writer.copyBits(from: rbsp, range: 0 ..< bsrFlagPos)
            writeBitstreamRestrictionZeroReorder(&writer)
            return insertEmulationPrevention(writer.finishRbsp())
        }
        guard reader.readBit() != nil, // motion_vectors_over_pic_boundaries_flag
              reader.readUE() != nil, // max_bytes_per_pic_denom
              reader.readUE() != nil, // max_bits_per_mb_denom
              reader.readUE() != nil, // log2_max_mv_length_horizontal
              reader.readUE() != nil else { return nil } // log2_max_mv_length_vertical
        let reorderStart = reader.bitPosition
        guard let reorderFrames = reader.readUE(),
              let maxBuffering = reader.readUE() else { return nil }
        let reorderEnd = reader.bitPosition
        if reorderFrames == 0, maxBuffering <= 1 {
            return nil // Already zero-reorder!
        }
        guard reorderEnd <= stopBit else { return nil }
        var writer = BitstreamWriter()
        writer.copyBits(from: rbsp, range: 0 ..< reorderStart)
        writer.writeUE(0) // max_num_reorder_frames = 0
        writer.writeUE(1) // max_dec_frame_buffering = 1
        writer.copyBits(from: rbsp, range: reorderEnd ..< stopBit)
        return insertEmulationPrevention(writer.finishRbsp())
    }

    private static func writeBitstreamRestrictionZeroReorder(_ writer: inout BitstreamWriter) {
        writer.writeBit(1) // bitstream_restriction_flag = 1
        writer.writeBit(1) // motion_vectors_over_pic_boundaries_flag = 1
        writer.writeUE(0) // max_bytes_per_pic_denom = 0
        writer.writeUE(0) // max_bits_per_mb_denom = 0
        writer.writeUE(15) // log2_max_mv_length_horizontal = 15
        writer.writeUE(15) // log2_max_mv_length_vertical = 15
        writer.writeUE(0) // max_num_reorder_frames = 0
        writer.writeUE(1) // max_dec_frame_buffering = 1
    }

    private static func skipH264SpsBeforeVui(_ reader: inout BitstreamReader) -> Bool {
        reader.skipBits(8) // NAL header
        guard let profileIdc = reader.readBits(8) else { return false }
        reader.skipBits(16) // constraint flags + level_idc
        guard reader.readUE() != nil else { return false } // seq_parameter_set_id
        if h264HighProfiles.contains(profileIdc), !skipH264HighProfileFields(&reader) {
            return false
        }
        guard reader.readUE() != nil, let pocType = reader.readUE(),
              skipH264PocFields(&reader, pocType: pocType),
              reader.readUE() != nil, // max_num_ref_frames
              reader.readBit() != nil, // gaps_in_frame_num_value_allowed_flag
              reader.readUE() != nil, // pic_width_in_mbs_minus1
              reader.readUE() != nil, // pic_height_in_map_units_minus1
              let frameMbsOnly = reader.readBit() else { return false }
        if frameMbsOnly == 0, reader.readBit() == nil {
            return false
        }
        guard reader.readBit() != nil, // direct_8x8_inference_flag
              let cropFlag = reader.readBit() else { return false }
        if cropFlag == 1 {
            guard reader.readUE() != nil, reader.readUE() != nil,
                  reader.readUE() != nil, reader.readUE() != nil else { return false }
        }
        return true
    }

    private static func skipH264HighProfileFields(_ reader: inout BitstreamReader) -> Bool {
        guard let chromaFormatIdc = reader.readUE() else { return false }
        if chromaFormatIdc == 3, reader.readBit() == nil {
            return false
        }
        guard reader.readUE() != nil, reader.readUE() != nil,
              reader.readBit() != nil,
              let scalingPresent = reader.readBit() else { return false }
        guard scalingPresent == 1 else { return true }
        let count = chromaFormatIdc != 3 ? 8 : 12
        for idx in 0 ..< count {
            guard let present = reader.readBit() else { return false }
            if present == 1, !skipH264ScalingList(&reader, size: idx < 6 ? 16 : 64) {
                return false
            }
        }
        return true
    }

    private static func skipH264ScalingList(_ reader: inout BitstreamReader, size: Int) -> Bool {
        var lastScale = 8
        var nextScale = 8
        for _ in 0 ..< size {
            if nextScale != 0 {
                guard let delta = reader.readSE() else { return false }
                nextScale = (lastScale + Int(delta) + 256) % 256
            }
            lastScale = nextScale == 0 ? lastScale : nextScale
        }
        return true
    }

    private static func skipH264PocFields(_ reader: inout BitstreamReader, pocType: UInt32) -> Bool {
        if pocType == 0 {
            return reader.readUE() != nil
        }
        if pocType == 1 {
            guard reader.readBit() != nil,
                  reader.readSE() != nil,
                  reader.readSE() != nil,
                  let numCycle = reader.readUE() else { return false }
            for _ in 0 ..< Int(numCycle) where reader.readSE() == nil {
                return false
            }
        }
        return true
    }

    private static func skipH264VuiPrefix(_ reader: inout BitstreamReader) -> Bool {
        skipH264VuiDisplayFlags(&reader) && skipH264VuiHrdFlags(&reader)
    }

    private static func skipH264VuiDisplayFlags(_ reader: inout BitstreamReader) -> Bool {
        if reader.readBit() == 1 { // aspect_ratio_info_present_flag
            guard let idc = reader.readBits(8) else { return false }
            if idc == 255 {
                reader.skipBits(32)
            }
        }
        if reader.readBit() == 1 { // overscan_info_present_flag
            reader.skipBits(1)
        }
        if reader.readBit() == 1 { // video_signal_type_present_flag
            reader.skipBits(4)
            if reader.readBit() == 1 { // colour_description_present_flag
                reader.skipBits(24)
            }
        }
        if reader.readBit() == 1 { // chroma_loc_info_present_flag
            guard reader.readUE() != nil, reader.readUE() != nil else { return false }
        }
        if reader.readBit() == 1 { // timing_info_present_flag
            reader.skipBits(65)
        }
        return reader.bitPosition <= reader.totalBits
    }

    private static func skipH264VuiHrdFlags(_ reader: inout BitstreamReader) -> Bool {
        guard let nalHrd = reader.readBit() else { return false }
        if nalHrd == 1, !skipH264Hrd(&reader) {
            return false
        }
        guard let vclHrd = reader.readBit() else { return false }
        if vclHrd == 1, !skipH264Hrd(&reader) {
            return false
        }
        if nalHrd == 1 || vclHrd == 1 {
            reader.skipBits(1) // low_delay_hrd_flag
        }
        return reader.readBit() != nil // pic_struct_present_flag
    }

    private static func skipH264Hrd(_ reader: inout BitstreamReader) -> Bool {
        guard let cpbCntMinus1 = reader.readUE(), reader.readBits(8) != nil else { return false }
        for _ in 0 ... Int(cpbCntMinus1) {
            guard reader.readUE() != nil, reader.readUE() != nil, reader.readBit() != nil else { return false }
        }
        reader.skipBits(20)
        return reader.bitPosition <= reader.totalBits
    }
}
