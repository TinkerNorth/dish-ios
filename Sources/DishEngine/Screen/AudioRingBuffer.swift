// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Synchronization

/// Raw non-class POD storage backing `AudioRingBuffer` so CoreAudio's real-time
/// render callback reads PCM through a raw pointer with ZERO Swift ARC retain/
/// release, ZERO heap allocations, and ZERO locks.
package struct AudioRingStorage: ~Copyable {
    let samplesAddress: Int
    let frameCapacity: Int
    let frameMask: Int
    let writeFrame: Atomic<Int>
    let readFrame: Atomic<Int>
    let underrunFrames: Atomic<Int>
    let overrunFrames: Atomic<Int>

    init(samplesAddress: Int, frameCapacity: Int) {
        self.samplesAddress = samplesAddress
        self.frameCapacity = frameCapacity
        frameMask = frameCapacity - 1
        writeFrame = Atomic<Int>(0)
        readFrame = Atomic<Int>(0)
        underrunFrames = Atomic<Int>(0)
        overrunFrames = Atomic<Int>(0)
    }
}

/// Real-time consumer read operating directly on `UnsafeMutablePointer<AudioRingStorage>`
/// with zero Swift class bridging, zero ARC, zero locks, and zero allocations.
@discardableResult
package func audioRingReadInterleavedFloat32(
    _ storage: UnsafeMutablePointer<AudioRingStorage>,
    into destination: UnsafeMutablePointer<Float>,
    frameCount: Int
) -> Int {
    guard frameCount > 0,
          let base = UnsafeMutablePointer<Float>(bitPattern: storage.pointee.samplesAddress) else { return 0 }
    let capacity = storage.pointee.frameCapacity
    let mask = storage.pointee.frameMask
    let channels = AudioRingBuffer.channels

    let read = storage.pointee.readFrame.load(ordering: .relaxed)
    let write = storage.pointee.writeFrame.load(ordering: .acquiring)
    let available = max(write &- read, 0)
    let toRead = min(frameCount, available)

    if toRead > 0 {
        let startFrame = read & mask
        let firstPart = min(toRead, capacity - startFrame)
        let secondPart = toRead - firstPart
        let srcFirst = base.advanced(by: startFrame * channels)
        destination.update(from: srcFirst, count: firstPart * channels)
        if secondPart > 0 {
            let dstSecond = destination.advanced(by: firstPart * channels)
            dstSecond.update(from: base, count: secondPart * channels)
        }
        storage.pointee.readFrame.store(read &+ toRead, ordering: .releasing)
    }

    if toRead < frameCount {
        let missingFrames = frameCount - toRead
        let silenceStart = destination.advanced(by: toRead * channels)
        silenceStart.update(repeating: 0, count: missingFrames * channels)
        storage.pointee.underrunFrames.wrappingAdd(missingFrames, ordering: .relaxed)
    }
    return toRead
}

/// Lock-free single-producer, single-consumer (SPSC) ring buffer for 48 kHz
/// stereo interleaved Float32 PCM frames.
///
/// Producer: media-lane audio decode path (`writeInterleavedFloat32`).
/// Consumer: RemoteIO `AudioUnit` render callback (`audioRingReadInterleavedFloat32`).
/// Neither side allocates, locks, retains Swift objects, or calls ObjC runtime hooks.
package final class AudioRingBuffer: Sendable {

    package static let channels = 2
    /// Default capacity: 8,192 stereo frames (~170 ms at 48 kHz), power of two.
    package static let defaultFrameCapacity = 8192

    /// Address of heap-allocated `AudioRingStorage` stored as `Int` for strict
    /// Swift 6 `Sendable` conformance without unchecked concurrency.
    private let storageAddress: Int

    package init(frameCapacity: Int = AudioRingBuffer.defaultFrameCapacity) {
        let clamped = max(frameCapacity, 512)
        var powerOfTwo = 1
        while powerOfTwo < clamped {
            powerOfTwo <<= 1
        }
        let sampleCount = powerOfTwo * Self.channels
        let samplePtr = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
        samplePtr.initialize(repeating: 0, count: sampleCount)
        let headerPtr = UnsafeMutablePointer<AudioRingStorage>.allocate(capacity: 1)
        headerPtr.initialize(to: AudioRingStorage(samplesAddress: Int(bitPattern: samplePtr), frameCapacity: powerOfTwo))
        storageAddress = Int(bitPattern: headerPtr)
    }

    deinit {
        if let headerPtr = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) {
            let sampleCount = headerPtr.pointee.frameCapacity * Self.channels
            if let samplePtr = UnsafeMutablePointer<Float>(bitPattern: headerPtr.pointee.samplesAddress) {
                samplePtr.deinitialize(count: sampleCount)
                samplePtr.deallocate()
            }
            headerPtr.deinitialize(count: 1)
            headerPtr.deallocate()
        }
    }

    /// Raw pointer to `AudioRingStorage` handed directly to RemoteIO's `inputProcRefCon`.
    package var rawStoragePointer: UnsafeMutableRawPointer? {
        UnsafeMutableRawPointer(bitPattern: storageAddress)
    }

    /// Number of stereo frames currently queued for playback.
    package var bufferedFrames: Int {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return 0 }
        let write = storage.pointee.writeFrame.load(ordering: .acquiring)
        let read = storage.pointee.readFrame.load(ordering: .acquiring)
        return max(write &- read, 0)
    }

    /// Total frames padded with silence due to buffer underrun.
    package var totalUnderrunFrames: Int {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return 0 }
        return storage.pointee.underrunFrames.load(ordering: .relaxed)
    }

    /// Total frames dropped because the buffer exceeded capacity.
    package var totalOverrunFrames: Int {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return 0 }
        return storage.pointee.overrunFrames.load(ordering: .relaxed)
    }

    /// Resets read/write indices when the audio unit is stopped.
    package func reset() {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return }
        storage.pointee.writeFrame.store(0, ordering: .releasing)
        storage.pointee.readFrame.store(0, ordering: .releasing)
    }

    /// Appends interleaved stereo Float32 frames from the producer thread.
    /// If the ring is full, drops the incoming overflow frames to stay bounded.
    @discardableResult
    package func writeInterleavedFloat32(_ source: UnsafePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0,
              let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress),
              let base = UnsafeMutablePointer<Float>(bitPattern: storage.pointee.samplesAddress) else { return 0 }
        let capacity = storage.pointee.frameCapacity
        let mask = storage.pointee.frameMask
        let write = storage.pointee.writeFrame.load(ordering: .relaxed)
        let read = storage.pointee.readFrame.load(ordering: .acquiring)
        let used = write &- read
        let free = max(capacity - used, 0)
        let toWrite = min(frameCount, free)
        if toWrite < frameCount {
            storage.pointee.overrunFrames.wrappingAdd(frameCount - toWrite, ordering: .relaxed)
        }
        guard toWrite > 0 else { return 0 }

        let startFrame = write & mask
        let firstPart = min(toWrite, capacity - startFrame)
        let secondPart = toWrite - firstPart
        let dstFirst = base.advanced(by: startFrame * Self.channels)
        dstFirst.update(from: source, count: firstPart * Self.channels)
        if secondPart > 0 {
            let srcSecond = source.advanced(by: firstPart * Self.channels)
            base.update(from: srcSecond, count: secondPart * Self.channels)
        }
        storage.pointee.writeFrame.store(write &+ toWrite, ordering: .releasing)
        return toWrite
    }

    /// Reads interleaved stereo Float32 frames into `destination`.
    @discardableResult
    package func readInterleavedFloat32(into destination: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return 0 }
        return audioRingReadInterleavedFloat32(storage, into: destination, frameCount: frameCount)
    }
}
