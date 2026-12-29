// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AVFoundation
import CoreMedia
import CoreVideo
import Darwin
import DishCore
import Foundation
import Security
import VideoToolbox

/// Display geometry, refresh ceiling, EDR headroom, `AVPlayer.availableHDRModes`,
/// and tvOS Match Dynamic Range state read on the scene side and carried into
/// `POST /api/screen` `viewer` offers and Moonlight launch/resume configs (`D-103`).
package struct ScreenDisplayMetrics: Equatable, Sendable {
    package var widthPx: Int
    package var heightPx: Int
    package var maxFps: Int
    /// Maximum potential EDR headroom (`UIScreen.potentialEDRHeadroom`); `<= 1.0` on SDR-only displays.
    package var maxEdrHeadroom: Double
    /// Live current EDR headroom (`UIScreen.currentEDRHeadroom`).
    package var currentEdrHeadroom: Double
    /// Optional peak luminance estimate in nits when the display supports HDR10/EDR.
    package var maxLuminanceNits: Int?
    /// True on Apple TV when `AVDisplayManager.isDisplayCriteriaMatchingEnabled`
    /// is enabled (even while UI is in 4K SDR before switching to HDR10!).
    package var displayCriteriaMatchingEnabled: Bool
    /// Supported HDR modes probed via `AVPlayer.availableHDRModes` (`"hdr10"`, `"hlg"`, `"dolbyVision"`).
    package var hdrModes: [String]

    package var supportsHdr10Display: Bool {
        maxEdrHeadroom > 1.0
            || currentEdrHeadroom > 1.0
            || displayCriteriaMatchingEnabled
            || hdrModes.contains("hdr10")
            || hdrModes.contains("dolbyVision")
    }

    package var supportsHlgDisplay: Bool {
        hdrModes.contains("hlg")
    }

    package init(
        widthPx: Int = 1920,
        heightPx: Int = 1080,
        maxFps: Int = 60,
        maxEdrHeadroom: Double = 1.0,
        currentEdrHeadroom: Double = 1.0,
        maxLuminanceNits: Int? = nil,
        displayCriteriaMatchingEnabled: Bool = false,
        hdrModes: [String] = []
    ) {
        self.widthPx = max(widthPx, 320)
        self.heightPx = max(heightPx, 240)
        self.maxFps = max(maxFps, 24)
        self.maxEdrHeadroom = max(maxEdrHeadroom, 1.0)
        self.currentEdrHeadroom = max(currentEdrHeadroom, 1.0)
        self.maxLuminanceNits = maxLuminanceNits
        self.displayCriteriaMatchingEnabled = displayCriteriaMatchingEnabled
        self.hdrModes = hdrModes
    }
}

/// Hardware feature probes used when describing this device as a Protocol 6/7
/// screen/sound viewer.
package enum ScreenHardwareCaps {

    /// Probes Apple's iOS 26 / tvOS 26 HDR playback eligibility cleanly
    /// on both iOS/iPadOS and tvOS (`D-103`).
    package static func availableHdrModes() -> [String] {
        AVPlayer.eligibleForHDRPlayback ? ["hdr10", "hlg"] : []
    }

    /// True when the CPU exposes hardware AES instructions (`FEAT_AES` on ARM64
    /// or `hw.optional.aes` on x86_64). Contract §Stream crypto: offer AES-256-GCM
    /// first only on hardware-AES devices; otherwise offer ChaCha20-Poly1305 only.
    package static func supportsHardwareAES() -> Bool {
        if sysctlBool("hw.optional.arm.FEAT_AES") {
            return true
        }
        return sysctlBool("hw.optional.aes")
    }

    /// Ordered AEAD preference list for `viewer.aead`.
    package static func supportedAeads() -> [String] {
        supportsHardwareAES()
            ? [MediaAead.aes256Gcm.rawValue, MediaAead.chacha20Poly1305.rawValue]
            : [MediaAead.chacha20Poly1305.rawValue]
    }

    /// True when VideoToolbox exposes hardware AV1 decode (A17 Pro / Apple TV 4K 4th gen+).
    package static func supportsHardwareAv1() -> Bool {
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    }

    /// Video codecs this device can decode via VideoToolbox.
    /// Hardware AV1 > HEVC > H.264 when supported.
    package static func supportedVideoCodecs(
        av1HardwareDecode: Bool? = nil,
        hevcHardwareDecode: Bool? = nil
    ) -> [String] {
        var codecs: [String] = []
        if av1HardwareDecode ?? supportsHardwareAv1() {
            codecs.append(ScreenVideoCodec.av1.rawValue)
        }
        if hevcHardwareDecode ?? VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) {
            codecs.append(ScreenVideoCodec.hevc.rawValue)
        }
        codecs.append(ScreenVideoCodec.h264.rawValue)
        return codecs
    }

    /// Cached one-time VideoToolbox hardware HEVC 4:4:4 RExt probe, completely
    /// independent of `supportsHardwareAv1()` (works on M1/M2/M3/A17+ hardware
    /// decoders without misclassifying AV1-less M1/M2 iPads as 4:4:4-incapable).
    private static let cachedHardwareHevc444Support: Bool = probeHardwareHevc444()

    /// True when VideoToolbox exposes hardware HEVC 4:4:4 RExt decode.
    package static func supportsHardwareChroma444(
        for codec: ScreenVideoCodec,
        hevc444HardwareDecode: Bool? = nil
    ) -> Bool {
        guard codec == .hevc else { return false }
        return hevc444HardwareDecode ?? cachedHardwareHevc444Support
    }

    private static func probeHardwareHevc444() -> Bool {
        guard VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
              let formatDesc = makeHevcRext444FormatDescription() else { return false }
        let spec: [CFString: Any] = [
            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true
        ]
        var session: VTDecompressionSession?
        let createRc = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDesc,
            decoderSpecification: spec as CFDictionary,
            imageBufferAttributes: nil,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        return createRc == noErr
    }

    /// Minimal valid 16×16 HEVC Main 4:4:4 8-bit RExt (`profile_idc = 4, chroma_format_idc = 3`)
    /// VPS/SPS/PPS format description used for real hardware 4:4:4 capability probing (`APP-EDGE-21`).
    package static func makeHevcRext444FormatDescription() -> CMVideoFormatDescription? {
        let vps: [UInt8] = [
            0x40, 0x01, 0x0C, 0x01, 0xFF, 0xFF, 0x04, 0x08, 0x00, 0x00, 0x03, 0x00,
            0x90, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x3C, 0x95, 0x98, 0x09
        ]
        let sps: [UInt8] = [
            0x42, 0x01, 0x01, 0x04, 0x08, 0x00, 0x00, 0x03, 0x00, 0x90, 0x00, 0x00,
            0x03, 0x00, 0x00, 0x03, 0x00, 0x3C, 0xA0, 0x10, 0x80, 0x40, 0x41, 0xFE, 0x4D, 0x90
        ]
        let pps: [UInt8] = [0x44, 0x01, 0xC1, 0x73, 0xD1, 0x89]
        var formatDesc: CMVideoFormatDescription?
        let status: OSStatus = vps.withUnsafeBufferPointer { vBuf in
            sps.withUnsafeBufferPointer { sBuf in
                pps.withUnsafeBufferPointer { pBuf in
                    guard let vBase = vBuf.baseAddress, let sBase = sBuf.baseAddress, let pBase = pBuf.baseAddress else {
                        return kCMFormatDescriptionError_InvalidParameter
                    }
                    let ptrs: [UnsafePointer<UInt8>] = [vBase, sBase, pBase]
                    let sizes = [vBuf.count, sBuf.count, pBuf.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 3,
                        parameterSetPointers: ptrs,
                        parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &formatDesc
                    )
                }
            }
        }
        return status == noErr ? formatDesc : nil
    }

    /// True when VideoToolbox exposes 10-bit hardware decode for `codec` (AV1 / HEVC Main10).
    package static func supportsHdr10Decode(for codec: ScreenVideoCodec) -> Bool {
        switch codec {
        case .av1:
            supportsHardwareAv1()
        case .hevc:
            VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        case .h264:
            false
        }
    }

    /// True when both the device display can output HDR10 (EDR > 1.0, HDR10 mode,
    /// or tvOS Match Dynamic Range) and VideoToolbox supports 10-bit hardware decode.
    package static func shouldAdvertiseHdr10(
        for codec: ScreenVideoCodec,
        display: ScreenDisplayMetrics,
        hevcHardwareDecode: Bool? = nil,
        av1HardwareDecode: Bool? = nil
    ) -> Bool {
        guard display.supportsHdr10Display else { return false }
        switch codec {
        case .av1:
            return av1HardwareDecode ?? supportsHardwareAv1()
        case .hevc:
            return hevcHardwareDecode ?? VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        case .h264:
            return false
        }
    }

    /// Maximum discrete output channels reported by `AVAudioSession` (`8`, `6`, or `2`).
    /// Reads current hardware cap first and falls back to `.playback` with `.mixWithOthers`
    /// so probing tvOS HDMI eARC never pauses background music when no stream is active
    /// (`AUD-6`, `APP-EDGE-10`).
    package static func maxAudioOutputChannels() -> Int {
        let session = AVAudioSession.sharedInstance()
        var maxCh = session.maximumOutputNumberOfChannels
        if maxCh < 6, session.category != .playback {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
            maxCh = session.maximumOutputNumberOfChannels
        }
        if maxCh >= 8 {
            return 8
        }
        if maxCh >= 6 {
            return 6
        }
        return 2
    }

    package static func currentAudioOutputDeviceName() -> String {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? ""
    }

    /// Peak luminance estimate in nits for `viewer.display.maxLuminanceNits` when HDR10 is advertised.
    package static func estimatedMaxLuminanceNits(for display: ScreenDisplayMetrics) -> Int? {
        if let explicit = display.maxLuminanceNits, explicit > 0 {
            return explicit
        }
        guard display.supportsHdr10Display else { return nil }
        let headroom = max(display.maxEdrHeadroom, display.currentEdrHeadroom)
        if headroom <= 1.0 {
            return 1000
        }
        return max(200, min(Int((headroom * 100.0).rounded()), 4000))
    }

    /// Mint 16 cryptographically random bytes for a viewer's ephemeral `viewerSalt`.
    package static func randomViewerSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: MediaCrypto.saltBytes)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: .min ... .max)
            }
        }
        return Data(bytes)
    }

    /// Builds the `viewer` block for `POST /api/screen`, advertising the client
    /// device's TRUE hardware/display/audio ceilings (NEVER clamped by launch-time
    /// `quickSettings`, because Satellite stores `viewer` as `baseViewer` and
    /// applies `quickSettings` on top!). Also advertises `liveCodecSwitch: true`
    /// so Protocol 7 codec/chroma swaps execute in-place without stream teardown.
    package static func viewerDescription(
        port: UInt16,
        viewerSalt: Data,
        display: ScreenDisplayMetrics,
        link: ViewerLinkKind = .wifi,
        cursor: Bool? = true,
        maxAudioChannels: Int? = nil,
        hevcHardwareDecode: Bool? = nil,
        av1HardwareDecode: Bool? = nil,
        hevc444HardwareDecode: Bool? = nil,
        quickSettings _: StreamQuickSettings = .defaults
    ) -> ScreenViewerDescription {
        let hasAv1 = av1HardwareDecode ?? supportsHardwareAv1()
        let hasHevc = hevcHardwareDecode ?? VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let allowHdr10 = (hasHevc || hasAv1) && display.supportsHdr10Display
        let videoCaps = buildVideoCapabilities(
            display: display,
            hasAv1: hasAv1,
            hasHevc: hasHevc,
            hevc444HardwareDecode: hevc444HardwareDecode
        )
        let preferredHwAudio = min(max(maxAudioChannels ?? maxAudioOutputChannels(), 2), 8)
        return ScreenViewerDescription(
            port: Int(port),
            salt: hexEncodeLower(viewerSalt),
            video: videoCaps,
            display: ScreenViewerDisplay(
                width: display.widthPx,
                height: display.heightPx,
                refreshHz: display.maxFps,
                hdr10: allowHdr10,
                maxLuminanceNits: allowHdr10 ? estimatedMaxLuminanceNits(for: display) : nil
            ),
            // ERR-WIRE-01: always advertise maxChannels = 8 (BS.775 fold-down ready),
            // preferredChannels = probed endpoint default, and top-level liveAudioSwitch = true.
            audio: ScreenViewerAudioCapability(
                codecs: ["opus"],
                maxChannels: 8,
                preferredChannels: preferredHwAudio
            ),
            aead: supportedAeads(),
            link: link.wireName,
            cursor: cursor,
            liveCodecSwitch: true,
            liveAudioSwitch: true
        )
    }

    private static func buildVideoCapabilities(
        display: ScreenDisplayMetrics,
        hasAv1: Bool,
        hasHevc: Bool,
        hevc444HardwareDecode: Bool?
    ) -> [ScreenViewerVideoCapability] {
        var codecs: [ScreenVideoCodec] = []
        if hasAv1 {
            codecs.append(.av1)
        }
        if hasHevc {
            codecs.append(.hevc)
        }
        codecs.append(.h264)
        // VideoToolbox hardware decoders handle at least 4K @ 240 fps; keep the
        // codec ceiling >= 4K240 so virtual-display supersampling or mid-stream
        // upgrades work freely while `display.{width,height,refreshHz}` governs Auto.
        let codecMaxWidth = max(display.widthPx, 3840)
        let codecMaxHeight = max(display.heightPx, 2160)
        let codecMaxFps = max(display.maxFps, 240)
        return codecs.map { codec in
            let supports444 = supportsHardwareChroma444(
                for: codec,
                hevc444HardwareDecode: hevc444HardwareDecode
            )
            let hdrAllowed = shouldAdvertiseHdr10(
                for: codec,
                display: display,
                hevcHardwareDecode: hasHevc,
                av1HardwareDecode: hasAv1
            )
            let chromaList: [String] = supports444 ? ["420", "444"] : ["420"]
            return ScreenViewerVideoCapability(
                codec: codec.rawValue,
                maxWidth: codecMaxWidth,
                maxHeight: codecMaxHeight,
                maxFps: codecMaxFps,
                hdr10: hdrAllowed,
                chroma: chromaList
            )
        }
    }

    private static func sysctlBool(_ name: String) -> Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = name.withCString { sysctlbyname($0, &value, &size, nil, 0) }
        return rc == 0 && value != 0
    }
}
