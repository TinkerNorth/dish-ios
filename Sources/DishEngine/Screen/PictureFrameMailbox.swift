// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import Darwin
import Foundation
import Synchronization

/// Opaque decoded video frame handle keeping `CoreVideo` out of pure UI stores.
package struct DecodedPictureFrame {
    package let buffer: CVPixelBuffer
    package let isHdr10: Bool

    package init(buffer: CVPixelBuffer, isHdr10: Bool) {
        self.buffer = buffer
        self.isHdr10 = isHdr10
    }

    package var asTuple: (buffer: CVPixelBuffer, isHdr10: Bool) {
        (buffer: buffer, isHdr10: isHdr10)
    }
}

/// Immutable `Sendable` holder for a `CMVideoFormatDescription` (retained via
/// `Unmanaged` bitPattern for strict Swift 6 `Sendable` without unchecked
/// concurrency) so `ScreenMediaClient` can hand the active SPS/VUI format
/// description straight to tvOS `AVDisplayCriteria(refreshRate:formatDescription:)`.
package final class VideoFormatDescriptionBox: Sendable {
    private let retainedAddress: Int

    package init(_ formatDescription: CMVideoFormatDescription) {
        retainedAddress = Int(bitPattern: Unmanaged.passRetained(formatDescription).toOpaque())
    }

    deinit {
        if let raw = UnsafeRawPointer(bitPattern: retainedAddress) {
            Unmanaged<CMVideoFormatDescription>.fromOpaque(raw).release()
        }
    }

    package var formatDescription: CMVideoFormatDescription? {
        guard let raw = UnsafeRawPointer(bitPattern: retainedAddress) else { return nil }
        return Unmanaged<CMVideoFormatDescription>.fromOpaque(raw).takeUnretainedValue()
    }
}

/// What a display is matched to while a picture is up: the format its decoder
/// named, and the refresh rate and the range its stream has.
package struct PictureDisplayFormat {
    package let format: VideoFormatDescriptionBox
    package let refreshHz: Int
    package let isHdr10: Bool

    package init(format: VideoFormatDescriptionBox, refreshHz: Int, isHdr10: Bool) {
        self.format = format
        self.refreshHz = refreshHz
        self.isHdr10 = isHdr10
    }
}

/// Lock-free single-slot exchange holding the newest `CMVideoFormatDescription`
/// emitted by VideoToolbox so `ThreadRole.mediaReceive` publishes SPS/VUI updates
/// with ZERO locks and tvOS `TVDisplayModeController` consumes them safely.
package final class FormatDescriptionMailbox: Sendable {
    private let mailbox = Mailbox<VideoFormatDescriptionBox>()

    package init() {}

    package func post(_ formatDescription: CMVideoFormatDescription) {
        mailbox.post(VideoFormatDescriptionBox(formatDescription))
    }

    package func takeLatest() -> VideoFormatDescriptionBox? {
        mailbox.take()
    }

    package func clear() {
        _ = mailbox.take()
    }
}

/// Zero-lock, zero-copy latest-frame slot handing decoded `CVPixelBuffer`s from
/// VideoToolbox's async output callback to `PictureSurfaceView`'s Metal render
/// loop. Packs `isHdr10` into bit 0 of the aligned `CVPixelBuffer` pointer word
/// so `(buffer, isHdr10)` transfers in ONE atomic `exchange` with zero torn
/// SDR/HDR10 transitions.
///
/// Owns its non-blocking render wake pipe for the entire lifetime of the mailbox
/// (closed strictly in `deinit`), so decode callbacks and cursor updates can
/// ALWAYS wake the off-main RT Metal thread immediately with ZERO fd
/// use-after-close across render-driver restarts or teardowns.
/// Lock-free HDR10 static display luminance metadata packed into a
/// single 64-bit `Atomic<Int64>` (`maxDisplayLuminance`, `minDisplayLuminance`,
/// `maxContentLightLevel`, `maxFrameAverageLightLevel`) so `ThreadRole.mediaReceive`
/// and `ThreadRole.render` exchange display luminance with zero locks/allocs.
package struct HdrLuminanceMetadata: Equatable, Sendable {
    package let maxDisplayLuminance: UInt16
    package let minDisplayLuminance: UInt16
    package let maxContentLightLevel: UInt16
    package let maxFrameAverageLightLevel: UInt16

    package init(
        maxDisplayLuminance: UInt16,
        minDisplayLuminance: UInt16,
        maxContentLightLevel: UInt16,
        maxFrameAverageLightLevel: UInt16
    ) {
        self.maxDisplayLuminance = maxDisplayLuminance
        self.minDisplayLuminance = minDisplayLuminance
        self.maxContentLightLevel = maxContentLightLevel
        self.maxFrameAverageLightLevel = maxFrameAverageLightLevel
    }

    /// Peak display luminance in cd/m² (nits), falling back to 1000 when unspecified.
    package var maxLuminanceNits: Float {
        maxDisplayLuminance > 0 ? Float(maxDisplayLuminance) : 1000.0
    }

    /// Minimum display luminance in cd/m² (0.0001 cd/m² wire units), falling back to 0.005.
    package var minLuminanceNits: Float {
        minDisplayLuminance > 0 ? Float(minDisplayLuminance) / 10000.0 : 0.005
    }

    package func pack() -> Int64 {
        let raw = UInt64(maxDisplayLuminance)
            | (UInt64(minDisplayLuminance) << 16)
            | (UInt64(maxContentLightLevel) << 32)
            | (UInt64(maxFrameAverageLightLevel) << 48)
        return Int64(bitPattern: raw)
    }

    package static func unpack(_ word: Int64) -> HdrLuminanceMetadata? {
        guard word != 0 else { return nil }
        let raw = UInt64(bitPattern: word)
        return HdrLuminanceMetadata(
            maxDisplayLuminance: UInt16(truncatingIfNeeded: raw),
            minDisplayLuminance: UInt16(truncatingIfNeeded: raw >> 16),
            maxContentLightLevel: UInt16(truncatingIfNeeded: raw >> 32),
            maxFrameAverageLightLevel: UInt16(truncatingIfNeeded: raw >> 48)
        )
    }
}

package final class PictureFrameMailbox: Sendable {
    private static let hdr10Bit: Int64 = 1
    private static let pointerMask: Int64 = ~1

    private let slot = Atomic<Int64>(0)
    private let publishedCount = Atomic<Int64>(0)
    private let hdrMetadataWord = Atomic<Int64>(0)
    private let wakeReadFd: Int32
    private let wakeWriteFd: Int32

    package init() {
        let (readFd, writeFd) = openNonBlockingWakePipe()
        wakeReadFd = readFd
        wakeWriteFd = writeFd
    }

    deinit {
        releaseBuffer(slot.exchange(0, ordering: .acquiringAndReleasing))
        if wakeWriteFd >= 0 {
            Darwin.close(wakeWriteFd)
        }
        if wakeReadFd >= 0 {
            Darwin.close(wakeReadFd)
        }
    }

    /// Lifetime-owned read end of the render wake pipe watched by `PictureRenderDriver`.
    package var renderWakeReadFd: Int32 {
        wakeReadFd
    }

    /// Writes 1 non-blocking byte to wake the RT render thread immediately (safe from
    /// any hot thread; the fd stays open for the entire lifetime of `PictureFrameMailbox`).
    package func signalRenderWake() {
        guard wakeWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        _ = withUnsafePointer(to: &byte) { Darwin.write(wakeWriteFd, $0, 1) }
    }

    /// Drains pending bytes from the render wake pipe on `ThreadRole.render`.
    package func drainRenderWakePipe() {
        guard wakeReadFd >= 0 else { return }
        var buf: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        withUnsafeMutableBytes(of: &buf) { raw in
            guard let ptr = raw.baseAddress else { return }
            while Darwin.read(wakeReadFd, ptr, raw.count) > 0 {}
        }
    }

    /// Publishes the newest decoded `CVPixelBuffer` together with its `isHdr10`
    /// flag atomically in a single tagged pointer word, releasing any superseded
    /// buffer that the renderer had not yet consumed, and wakes the RT render thread.
    package func post(_ buffer: CVPixelBuffer, isHdr10: Bool = false) {
        let rawBits = Int64(Int(bitPattern: Unmanaged.passRetained(buffer).toOpaque()))
        precondition((rawBits & Self.hdr10Bit) == 0, "CVPixelBuffer pointer must be aligned")
        let tagged = rawBits | (isHdr10 ? Self.hdr10Bit : 0)
        let replaced = slot.exchange(tagged, ordering: .acquiringAndReleasing)
        releaseBuffer(replaced)
        publishedCount.wrappingAdd(1, ordering: .relaxed)
        signalRenderWake()
    }

    /// Takes ownership of the newest `CVPixelBuffer`, or nil if none arrived
    /// since the last take.
    package func takeLatest() -> CVPixelBuffer? {
        takeLatestFrame()?.buffer
    }

    /// Takes ownership of the newest `CVPixelBuffer` together with its atomically
    /// paired HDR10 flag in a single exchange.
    package func takeLatestFrame() -> (buffer: CVPixelBuffer, isHdr10: Bool)? {
        let tagged = slot.exchange(0, ordering: .acquiringAndReleasing)
        let pointerBits = Int(tagged & Self.pointerMask)
        guard let raw = UnsafeRawPointer(bitPattern: pointerBits) else { return nil }
        let buffer = Unmanaged<CVPixelBuffer>.fromOpaque(raw).takeRetainedValue()
        let flagged = (tagged & Self.hdr10Bit) != 0
        let fmt = CVPixelBufferGetPixelFormatType(buffer)
        let tenBit = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || fmt == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        return (buffer, flagged || tenBit)
    }

    /// True when the currently pending frame slot carries the HDR10 tag bit.
    package var isLatestHdr10: Bool {
        (slot.load(ordering: .relaxed) & Self.hdr10Bit) != 0
    }

    /// Stores HDR10 static mastering luminance metadata atomically (zero locks).
    package func setHdrMetadata(_ metadata: HdrLuminanceMetadata?) {
        hdrMetadataWord.store(metadata?.pack() ?? 0, ordering: .releasing)
        signalRenderWake()
    }

    /// Lock-free packed mastering luminance word for render-thread change detection.
    package var hdrMetadataRawWord: Int64 {
        hdrMetadataWord.load(ordering: .acquiring)
    }

    /// Lock-free read of the current HDR10 mastering luminance metadata.
    package func currentHdrMetadata() -> HdrLuminanceMetadata? {
        HdrLuminanceMetadata.unpack(hdrMetadataWord.load(ordering: .acquiring))
    }

    /// Drops any pending frame immediately (called on stream teardown).
    package func clear() {
        releaseBuffer(slot.exchange(0, ordering: .acquiringAndReleasing))
        hdrMetadataWord.store(0, ordering: .releasing)
    }

    /// Monotonic count of frames posted since creation (diagnostic/test helper).
    package var framesPosted: Int64 {
        publishedCount.load(ordering: .relaxed)
    }

    private func releaseBuffer(_ tagged: Int64) {
        let pointerBits = Int(tagged & Self.pointerMask)
        guard let raw = UnsafeRawPointer(bitPattern: pointerBits) else { return }
        Unmanaged<CVPixelBuffer>.fromOpaque(raw).release()
    }
}

/// Lock-free viewport zoom & pan transform shared between touch pinch-zoom
/// gestures and the off-main RT Metal renderer (`ThreadRole.render`).
package final class ViewportTransformMailbox: Sendable {
    package struct Snapshot: Equatable, Sendable {
        package static let identity = Snapshot(scale: 1, panNdcX: 0, panNdcY: 0, sequence: 0)

        package let scale: Float
        package let panNdcX: Float
        package let panNdcY: Float
        package let sequence: UInt32

        package init(
            scale: Float = 1,
            panNdcX: Float = 0,
            panNdcY: Float = 0,
            sequence: UInt32 = 0
        ) {
            self.scale = scale
            self.panNdcX = panNdcX
            self.panNdcY = panNdcY
            self.sequence = sequence
        }
    }

    private let scaleBits = Atomic<UInt32>(Float(1.0).bitPattern)
    private let panNdcXBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let panNdcYBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let seq = Atomic<UInt32>(0)

    package init() {}

    package func update(scale: Float, panNdcX: Float, panNdcY: Float, wakeFrames: PictureFrameMailbox? = nil) {
        let clampedScale = max(1.0, min(scale, 4.0))
        scaleBits.store(clampedScale.bitPattern, ordering: .relaxed)
        panNdcXBits.store(panNdcX.bitPattern, ordering: .relaxed)
        panNdcYBits.store(panNdcY.bitPattern, ordering: .relaxed)
        seq.wrappingAdd(1, ordering: .releasing)
        wakeFrames?.signalRenderWake()
    }

    package func reset(wakeFrames: PictureFrameMailbox? = nil) {
        update(scale: 1.0, panNdcX: 0.0, panNdcY: 0.0, wakeFrames: wakeFrames)
    }

    package func read() -> Snapshot {
        let currentSeq = seq.load(ordering: .acquiring)
        return Snapshot(
            scale: Float(bitPattern: scaleBits.load(ordering: .relaxed)),
            panNdcX: Float(bitPattern: panNdcXBits.load(ordering: .relaxed)),
            panNdcY: Float(bitPattern: panNdcYBits.load(ordering: .relaxed)),
            sequence: currentSeq
        )
    }
}

/// Lock-free bundle handed directly to `PictureSurfaceView` so its off-main RT
/// Metal thread pulls decoded frames and hardware cursor updates without ever
/// touching `@MainActor @Observable` `ScreenSessionManager` at 60–120 Hz.
package struct PictureFrameSource: Sendable {
    package let frames: PictureFrameMailbox
    package let cursor: CursorStateMailbox
    package let viewport: ViewportTransformMailbox

    package init(
        frames: PictureFrameMailbox,
        cursor: CursorStateMailbox = CursorStateMailbox(),
        viewport: ViewportTransformMailbox = ViewportTransformMailbox()
    ) {
        self.frames = frames
        self.cursor = cursor
        self.viewport = viewport
    }
}

/// Live stream telemetry snapshotted lock-free at 2 Hz from the media lane for
/// the opt-in D-96 Telemetry HUD and PC detail `Picture` figures.
package struct ScreenStreamStats: Equatable, Sendable {
    package var width: Int
    package var height: Int
    package var fps: Int
    package var latencyMs: Int?
    package var rttMs: Int?
    package var decodeMs: Int?
    package var bitsPerSecond: UInt64
    package var lossPercent: Double
    package var codec: String?
    package var captureStrategy: String?
    package var stalled: Bool
    package var videoBlocked: Bool
    package var hasPicture: Bool
    package var hdr10: Bool

    package init(
        width: Int = 0,
        height: Int = 0,
        fps: Int = 0,
        latencyMs: Int? = nil,
        rttMs: Int? = nil,
        decodeMs: Int? = nil,
        bitsPerSecond: UInt64 = 0,
        lossPercent: Double = 0,
        codec: String? = nil,
        captureStrategy: String? = nil,
        stalled: Bool = false,
        videoBlocked: Bool = false,
        hasPicture: Bool = false,
        hdr10: Bool = false
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.latencyMs = latencyMs
        self.rttMs = rttMs
        self.decodeMs = decodeMs
        self.bitsPerSecond = bitsPerSecond
        self.lossPercent = lossPercent
        self.codec = codec
        self.captureStrategy = captureStrategy
        self.stalled = stalled
        self.videoBlocked = videoBlocked
        self.hasPicture = hasPicture
        self.hdr10 = hdr10
    }
}

/// Reference wrapper so `ScreenStreamStats` can ride a lock-free `Mailbox`.
package final class ScreenStreamStatsBox: Sendable {
    package let stats: ScreenStreamStats

    package init(_ stats: ScreenStreamStats) {
        self.stats = stats
    }
}
