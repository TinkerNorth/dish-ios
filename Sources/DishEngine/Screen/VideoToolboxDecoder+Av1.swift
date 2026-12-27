// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import Foundation

extension VideoToolboxDecoder {

    @discardableResult
    package func submit(header: AssembledFrameHeader, annexB: UnsafeRawBufferPointer, submitUs: UInt64) -> Bool {
        submit(
            frame: header.frame,
            annexB: annexB,
            isKeyframe: header.isKeyframe,
            isHdr10: header.isHdr10,
            isChroma444: header.isChroma444,
            captureUs: header.captureUs,
            encodeUs: header.encodeUs,
            sendTimeUs: header.sendTimeUs,
            captureAgeUs: header.captureAgeUs,
            arrivalUs: header.completedAtUs,
            submitUs: submitUs
        )
    }

    func updateAv1FormatIfNeeded(scanned: ScannedAnnexBFrame) -> Bool {
        guard let seqHeader = scanned.av1SequenceHeader ?? lastAv1SeqHeader else {
            return formatDescription != nil
        }
        guard seqHeader != lastAv1SeqHeader || formatDescription == nil else { return true }
        guard let info = AnnexBParser.parseAv1SequenceHeader(seqHeader) else {
            notifyFatalOnce()
            return false
        }
        var extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [
                "av1C": info.av1CRecord as CFData
            ],
            kCMFormatDescriptionExtension_BitsPerComponent: info.highBitDepth ? 10 : 8
        ]
        if let primaries = Self.cmColorPrimaries(forAv1Code: info.colorPrimaries) {
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = primaries
        }
        if let transfer = Self.cmTransferFunction(forAv1Code: info.transferCharacteristics) {
            extensions[kCMFormatDescriptionExtension_TransferFunction] = transfer
        }
        if let matrix = Self.cmYCbCrMatrix(forAv1Code: info.matrixCoefficients) {
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = matrix
        }
        var created: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_AV1,
            width: info.width,
            height: info.height,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &created
        )
        guard status == noErr, let created else {
            notifyFatalOnce()
            return false
        }
        lastAv1SeqHeader = seqHeader
        adoptFormatDescription(created, forceHdr10: info.isHdr10)
        return true
    }
}

package extension VideoToolboxDecoder {

    static func cmColorPrimaries(forAv1Code code: UInt8) -> CFString? {
        switch code {
        case 1: kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        case 9: kCMFormatDescriptionColorPrimaries_ITU_R_2020
        case 12: kCMFormatDescriptionColorPrimaries_P3_D65
        default: nil
        }
    }

    static func cmTransferFunction(forAv1Code code: UInt8) -> CFString? {
        switch code {
        case 1, 6, 14, 15: kCMFormatDescriptionTransferFunction_ITU_R_709_2
        case 13: kCMFormatDescriptionTransferFunction_sRGB
        case 16: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
        case 18: kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
        default: nil
        }
    }

    static func cmYCbCrMatrix(forAv1Code code: UInt8) -> CFString? {
        switch code {
        case 1: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        case 6: kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4
        case 9: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
        default: nil
        }
    }
}
