// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization

/// Standard cursor shape IDs carried in Protocol 7 `CURSOR` (`0x07`) packets
/// with `CURSOR_FLAG_STANDARD_SHAPE = 0x04` (13-byte zero-bitmap fast path).
package enum StandardCursorShape: UInt8, Equatable, Sendable {
    case custom = 0
    case arrow = 1
    case ibeam = 2
    case hand = 3
    case wait = 4
    case crosshair = 5
    case resizeNS = 6
    case resizeEW = 7
    case resizeNESW = 8
    case resizeNWSE = 9
    case move = 10
    case notAllowed = 11
}

/// Immutable cursor bitmap shape published atomically when `shapeGen` updates.
package final class CursorShapeBitmap: Sendable {
    package let shapeGen: UInt16
    package let width: Int
    package let height: Int
    package let hotspotX: Int
    package let hotspotY: Int
    package let rgbaBytes: Data

    package init(
        shapeGen: UInt16,
        width: Int,
        height: Int,
        hotspotX: Int,
        hotspotY: Int,
        rgbaBytes: Data
    ) {
        self.shapeGen = shapeGen
        self.width = width
        self.height = height
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
        self.rgbaBytes = rgbaBytes
    }
}

/// Lock-free snapshot read by `PictureMetalRenderer` on its dedicated RT render
/// thread to composite the host's hardware cursor in the exact same Metal pass.
package struct CursorRenderState: Equatable, Sendable {
    package let visible: Bool
    package let x: Int
    package let y: Int
    package let hotspotX: Int
    package let hotspotY: Int
    package let shapeGen: UInt16
    package let standardShape: StandardCursorShape

    package init(
        visible: Bool = false,
        x: Int = 0,
        y: Int = 0,
        hotspotX: Int = 0,
        hotspotY: Int = 0,
        shapeGen: UInt16 = 0,
        standardShape: StandardCursorShape = .arrow
    ) {
        self.visible = visible
        self.x = x
        self.y = y
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
        self.shapeGen = shapeGen
        self.standardShape = standardShape
    }
}

/// Lock-free hardware cursor state mailbox shared between `ThreadRole.mediaReceive`
/// (single writer) and `PictureMetalRenderer` (single RT render reader).
///
/// Position-only and standard-shape updates pack into two 64-bit atomics (ZERO
/// heap allocations, ZERO locks, ZERO ARC traffic). Custom RGBA32 shapes publish
/// through a wait-free `Mailbox` only when `shapeGen` changes.
package final class CursorStateMailbox: Sendable {
    /// Word 0: `[visible(1) | standardShape(7) | shapeGen(16) | x(16) | y(16)]` (bits 0..55)
    private let posAndFlagsWord = Atomic<UInt64>(0)
    /// Word 1: `[hotspotX(16) | hotspotY(16) | updateSeq(32)]`
    private let hotspotAndSeqWord = Atomic<UInt64>(0)
    private let shapeMailbox = Mailbox<CursorShapeBitmap>()
    private let renderWakeMailbox: PictureFrameMailbox?

    package init(renderWakeMailbox: PictureFrameMailbox? = nil) {
        self.renderWakeMailbox = renderWakeMailbox
    }

    /// Zero-allocation hot-path update for position/visibility/standard-shape packets.
    package func updatePosition(
        visible: Bool,
        x: Int16,
        y: Int16,
        hotspotX: UInt16,
        hotspotY: UInt16,
        shapeGen: UInt16,
        standardShapeId: UInt8?
    ) {
        let visBit: UInt64 = visible ? 1 : 0
        let shapeBits = UInt64((standardShapeId ?? 0) & 0x7F) << 1
        let genBits = UInt64(shapeGen) << 8
        let xBits = UInt64(UInt16(bitPattern: x)) << 24
        let yBits = UInt64(UInt16(bitPattern: y)) << 40
        posAndFlagsWord.store(visBit | shapeBits | genBits | xBits | yBits, ordering: .releasing)

        let prevSeq = UInt32(truncatingIfNeeded: hotspotAndSeqWord.load(ordering: .relaxed) >> 32)
        let nextSeq = UInt64(prevSeq &+ 1) << 32
        let hotBits = UInt64(hotspotX) | (UInt64(hotspotY) << 16)
        hotspotAndSeqWord.store(hotBits | nextSeq, ordering: .releasing)
        renderWakeMailbox?.signalRenderWake()
    }

    /// Publishes an assembled RGBA32 custom cursor bitmap off the hot position word
    /// without acquiring any lock (wait-free single-slot mailbox).
    package func publishBitmap(_ bitmap: CursorShapeBitmap) {
        shapeMailbox.post(bitmap)
        let prev = hotspotAndSeqWord.load(ordering: .relaxed)
        let prevSeq = UInt32(truncatingIfNeeded: prev >> 32)
        let hotBits = prev & 0xFFFF_FFFF
        hotspotAndSeqWord.store(hotBits | (UInt64(prevSeq &+ 1) << 32), ordering: .releasing)
        renderWakeMailbox?.signalRenderWake()
    }

    /// Clears cursor visibility on stream teardown.
    package func clear() {
        posAndFlagsWord.store(0, ordering: .releasing)
        _ = shapeMailbox.take()
    }

    /// Wait-free read of current cursor coordinates, visibility, and standard shape.
    package func readState() -> CursorRenderState {
        let word0 = posAndFlagsWord.load(ordering: .acquiring)
        let word1 = hotspotAndSeqWord.load(ordering: .acquiring)
        let visible = (word0 & 1) != 0
        let shapeRaw = UInt8((word0 >> 1) & 0x7F)
        let shapeGen = UInt16((word0 >> 8) & 0xFFFF)
        let x = Int(Int16(bitPattern: UInt16((word0 >> 24) & 0xFFFF)))
        let y = Int(Int16(bitPattern: UInt16((word0 >> 40) & 0xFFFF)))
        let hotX = Int(word1 & 0xFFFF)
        let hotY = Int((word1 >> 16) & 0xFFFF)
        return CursorRenderState(
            visible: visible,
            x: x,
            y: y,
            hotspotX: hotX,
            hotspotY: hotY,
            shapeGen: shapeGen,
            standardShape: StandardCursorShape(rawValue: shapeRaw) ?? .arrow
        )
    }

    /// Lock-free take of the latest pending custom RGBA32 bitmap (zero locks on
    /// both `mediaReceive` and the RT render thread). The render thread retains
    /// the returned bitmap until superseded by a newer `shapeGen`.
    package func takePendingBitmap() -> CursorShapeBitmap? {
        shapeMailbox.take()
    }

    /// Monotonic update sequence for coalescing render wakes.
    package var updateSequence: UInt32 {
        UInt32(truncatingIfNeeded: hotspotAndSeqWord.load(ordering: .acquiring) >> 32)
    }
}

/// Single-threaded chunk reassembler owned by `MediaReceiveRunner` to assemble
/// multi-chunk RGBA32 custom cursor shapes before publishing to `CursorStateMailbox`.
final class CursorShapeAssembler {
    private static let maxDimension = 256
    private static let maxChunks = 64

    private var activeGen: UInt16 = 0
    private var width = 0
    private var height = 0
    private var hotspotX = 0
    private var hotspotY = 0
    private var chunkTotal = 0
    private var receivedMask: UInt64 = 0
    private var chunks: [Data] = []

    func ingest(_ packet: MediaCursorPacket, into mailbox: CursorStateMailbox) {
        mailbox.updatePosition(
            visible: packet.isVisible,
            x: packet.x,
            y: packet.y,
            hotspotX: packet.hotspotX,
            hotspotY: packet.hotspotY,
            shapeGen: packet.shapeGen,
            standardShapeId: packet.standardShapeId
        )
        guard let chunk = packet.shapeChunk,
              chunk.width > 0, chunk.height > 0,
              Int(chunk.width) <= Self.maxDimension, Int(chunk.height) <= Self.maxDimension,
              chunk.chunkTotal > 0, Int(chunk.chunkTotal) <= Self.maxChunks,
              chunk.chunkIndex < chunk.chunkTotal else { return }

        let total = Int(chunk.chunkTotal)
        if packet.shapeGen != activeGen || Int(chunk.width) != width || Int(chunk.height) != height || total != chunkTotal {
            activeGen = packet.shapeGen
            width = Int(chunk.width)
            height = Int(chunk.height)
            hotspotX = Int(packet.hotspotX)
            hotspotY = Int(packet.hotspotY)
            chunkTotal = total
            receivedMask = 0
            chunks = Array(repeating: Data(), count: total)
        }
        let idx = Int(chunk.chunkIndex)
        chunks[idx] = chunk.bytes
        receivedMask |= (UInt64(1) << idx)
        let fullMask: UInt64 = total == 64 ? UInt64.max : ((UInt64(1) << total) - 1)
        guard receivedMask == fullMask else { return }
        assembleAndPublishBitmap(into: mailbox)
    }

    private func assembleAndPublishBitmap(into mailbox: CursorStateMailbox) {
        let expectedBytes = width * height * 4
        var assembled = Data()
        assembled.reserveCapacity(expectedBytes)
        for part in chunks {
            assembled.append(part)
        }
        guard assembled.count >= expectedBytes else { return }
        if assembled.count > expectedBytes {
            assembled.removeSubrange(expectedBytes...)
        }
        mailbox.publishBitmap(CursorShapeBitmap(
            shapeGen: activeGen,
            width: width,
            height: height,
            hotspotX: hotspotX,
            hotspotY: hotspotY,
            rgbaBytes: assembled
        ))
    }

    func reset() {
        activeGen = 0
        width = 0
        height = 0
        chunkTotal = 0
        receivedMask = 0
        chunks.removeAll(keepingCapacity: true)
    }
}
