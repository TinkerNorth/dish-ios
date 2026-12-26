// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Synchronization

/// Lock-free single-producer, single-consumer (SPSC) ring buffer for 48 kHz
/// stereo interleaved Float32 PCM frames.
///
/// Producer: media-lane audio decode path (`writeInterleavedFloat32`).
/// Consumer: RemoteIO `AudioUnit` render callback (`readInterleavedFloat32`).
/// Neither side allocates, locks, or calls Objective-C/Swift runtime hooks.
package final class AudioRingBuffer: Sendable {

    package static let channels = 2
    /// Default capacity: 8,192 stereo frames (~170 ms at 48 kHz), power of two.
    package static let defaultFrameCapacity = 8192

    private let frameCapacity: Int
    private let frameMask: Int
    /// Raw heap storage address stored as `Int` for strict Swift 6 `Sendable`
    /// conformance without unchecked concurrency.
    private let storageAddress: Int
    private let writeFrame = Atomic<Int>(0)
    private let readFrame = Atomic<Int>(0)
    private let underrunFrames = Atomic<Int>(0)
    private let overrunFrames = Atomic<Int>(0)

    package init(frameCapacity: Int = AudioRingBuffer.defaultFrameCapacity) {
        let clamped = max(frameCapacity, 512)
        var powerOfTwo = 1
        while powerOfTwo < clamped {
            powerOfTwo <<= 1
        }
        self.frameCapacity = powerOfTwo
        frameMask = powerOfTwo - 1
        let sampleCount = powerOfTwo * Self.channels
        let ptr = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
        ptr.initialize(repeating: 0, count: sampleCount)
        storageAddress = Int(bitPattern: ptr)
    }

    deinit {
        if let ptr = UnsafeMutablePointer<Float>(bitPattern: storageAddress) {
            ptr.deinitialize(count: frameCapacity * Self.channels)
            ptr.deallocate()
        }
    }

    /// Number of stereo frames currently queued for playback.
    package var bufferedFrames: Int {
        let write = writeFrame.load(ordering: .acquiring)
        let read = readFrame.load(ordering: .acquiring)
        return max(write &- read, 0)
    }

    /// Total frames padded with silence due to buffer underrun.
    package var totalUnderrunFrames: Int {
        underrunFrames.load(ordering: .relaxed)
    }

    /// Total frames dropped because the buffer exceeded capacity.
    package var totalOverrunFrames: Int {
        overrunFrames.load(ordering: .relaxed)
    }

    /// Resets read/write indices when the audio unit is stopped.
    package func reset() {
        writeFrame.store(0, ordering: .releasing)
        readFrame.store(0, ordering: .releasing)
    }

    /// Appends interleaved stereo Float32 frames from the producer thread.
    /// If the ring is full, drops the incoming overflow frames to stay bounded.
    @discardableResult
    package func writeInterleavedFloat32(_ source: UnsafePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0, let base = UnsafeMutablePointer<Float>(bitPattern: storageAddress) else { return 0 }
        let write = writeFrame.load(ordering: .relaxed)
        let read = readFrame.load(ordering: .acquiring)
        let used = write &- read
        let free = max(frameCapacity - used, 0)
        let toWrite = min(frameCount, free)
        if toWrite < frameCount {
            overrunFrames.wrappingAdd(frameCount - toWrite, ordering: .relaxed)
        }
        guard toWrite > 0 else { return 0 }

        let startFrame = write & frameMask
        let firstPart = min(toWrite, frameCapacity - startFrame)
        let secondPart = toWrite - firstPart
        let dstFirst = base.advanced(by: startFrame * Self.channels)
        dstFirst.update(from: source, count: firstPart * Self.channels)
        if secondPart > 0 {
            let srcSecond = source.advanced(by: firstPart * Self.channels)
            base.update(from: srcSecond, count: secondPart * Self.channels)
        }
        writeFrame.store(write &+ toWrite, ordering: .releasing)
        return toWrite
    }

    /// Reads interleaved stereo Float32 frames into `destination` on the real-time
    /// audio render thread. Fills any shortfall with zeroed silence.
    @discardableResult
    package func readInterleavedFloat32(into destination: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0, let base = UnsafeMutablePointer<Float>(bitPattern: storageAddress) else { return 0 }
        let read = readFrame.load(ordering: .relaxed)
        let write = writeFrame.load(ordering: .acquiring)
        let available = max(write &- read, 0)
        let toRead = min(frameCount, available)

        if toRead > 0 {
            let startFrame = read & frameMask
            let firstPart = min(toRead, frameCapacity - startFrame)
            let secondPart = toRead - firstPart
            let srcFirst = base.advanced(by: startFrame * Self.channels)
            destination.update(from: srcFirst, count: firstPart * Self.channels)
            if secondPart > 0 {
                let dstSecond = destination.advanced(by: firstPart * Self.channels)
                dstSecond.update(from: base, count: secondPart * Self.channels)
            }
            readFrame.store(read &+ toRead, ordering: .releasing)
        }

        if toRead < frameCount {
            let missingFrames = frameCount - toRead
            let silenceStart = destination.advanced(by: toRead * Self.channels)
            silenceStart.update(repeating: 0, count: missingFrames * Self.channels)
            underrunFrames.wrappingAdd(missingFrames, ordering: .relaxed)
        }
        return toRead
    }
}
