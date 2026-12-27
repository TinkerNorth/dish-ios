// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import Foundation

/// Zero-lock, zero-copy latest-frame slot handing decoded `CVPixelBuffer`s from
/// VideoToolbox's async output callback to `PictureSurfaceView`'s Metal render
/// loop. Packs `isHdr10` into bit 0 of the aligned `CVPixelBuffer` pointer word
/// so `(buffer, isHdr10)` transfers in ONE atomic `exchange` with zero torn
/// SDR/HDR10 transitions.
package final class PictureFrameMailbox: Sendable {
    private static let hdr10Bit: Int64 = 1
    private static let pointerMask: Int64 = ~1

    private let slot = AtomicWord(0)
    private let publishedCount = AtomicWord(0)

    package init() {}

    deinit {
        releaseBuffer(slot.exchange(0))
    }

    /// Publishes the newest decoded `CVPixelBuffer` together with its `isHdr10`
    /// flag atomically in a single tagged pointer word, releasing any superseded
    /// buffer that the display link had not yet consumed.
    package func post(_ buffer: CVPixelBuffer, isHdr10: Bool = false) {
        let rawBits = Int64(Int(bitPattern: Unmanaged.passRetained(buffer).toOpaque()))
        precondition((rawBits & Self.hdr10Bit) == 0, "CVPixelBuffer pointer must be aligned")
        let tagged = rawBits | (isHdr10 ? Self.hdr10Bit : 0)
        let replaced = slot.exchange(tagged)
        releaseBuffer(replaced)
        publishedCount.fetchAddRelaxed(1)
    }

    /// Takes ownership of the newest `CVPixelBuffer`, or nil if none arrived
    /// since the last take.
    package func takeLatest() -> CVPixelBuffer? {
        takeLatestFrame()?.buffer
    }

    /// Takes ownership of the newest `CVPixelBuffer` together with its atomically
    /// paired HDR10 flag in a single exchange.
    package func takeLatestFrame() -> (buffer: CVPixelBuffer, isHdr10: Bool)? {
        let tagged = slot.exchange(0)
        let pointerBits = Int(tagged & Self.pointerMask)
        guard let raw = UnsafeRawPointer(bitPattern: pointerBits) else { return nil }
        let buffer = Unmanaged<CVPixelBuffer>.fromOpaque(raw).takeRetainedValue()
        let flagged = (tagged & Self.hdr10Bit) != 0
        let tenBit = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        return (buffer, flagged || tenBit)
    }

    /// True when the currently pending frame slot carries the HDR10 tag bit.
    package var isLatestHdr10: Bool {
        (slot.loadRelaxed() & Self.hdr10Bit) != 0
    }

    /// Drops any pending frame immediately (called on stream teardown).
    package func clear() {
        releaseBuffer(slot.exchange(0))
    }

    /// Monotonic count of frames posted since creation (diagnostic/test helper).
    package var framesPosted: Int64 {
        publishedCount.loadRelaxed()
    }

    private func releaseBuffer(_ tagged: Int64) {
        let pointerBits = Int(tagged & Self.pointerMask)
        guard let raw = UnsafeRawPointer(bitPattern: pointerBits) else { return }
        Unmanaged<CVPixelBuffer>.fromOpaque(raw).release()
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
