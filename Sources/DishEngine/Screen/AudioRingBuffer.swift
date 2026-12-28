// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Synchronization

/// 128-byte Apple Silicon cache-line pad separating producer and consumer
/// atomics inside `AudioRingStorage` so CoreAudio's RT render thread and
/// `mediaReceive` incur ZERO false sharing.
package struct CacheLinePad128: Sendable {
    var p0: UInt64 = 0
    var p1: UInt64 = 0
    var p2: UInt64 = 0
    var p3: UInt64 = 0
    var p4: UInt64 = 0
    var p5: UInt64 = 0
    var p6: UInt64 = 0
    var p7: UInt64 = 0
    var p8: UInt64 = 0
    var p9: UInt64 = 0
    var p10: UInt64 = 0
    var p11: UInt64 = 0
    var p12: UInt64 = 0
    var p13: UInt64 = 0
    var p14: UInt64 = 0
    var p15: UInt64 = 0
}

/// Raw non-class POD storage backing `AudioRingBuffer` so CoreAudio's real-time
/// render callback reads PCM (stereo, 5.1, or 7.1) and runs adaptive PI
/// clock-drift fractional resampling through a raw pointer with ZERO Swift ARC
/// retain/release, ZERO heap allocations, and ZERO locks.
package struct AudioRingStorage: ~Copyable {
    let samplesAddress: Int
    let frameCapacity: Int
    let frameMask: Int
    let maxChannels: Int
    var channels: Int
    let targetDepthFrames: Int
    let driftResamplingEnabled: Bool
    var pad0 = CacheLinePad128()
    let writeFrame: Atomic<Int>
    let overrunFrames: Atomic<Int>
    var pad1 = CacheLinePad128()
    let readFrame: Atomic<Int>
    let underrunFrames: Atomic<Int>
    /// Lock-free independent local mute (`0` = audible, `1` = silenced locally
    /// while keeping the ring draining and PI servo primed with zero allocs/locks).
    let localMuted: Atomic<Int>
    /// Atomic bit-pattern mirror of PI resampling rate so observers read lock-free
    /// with zero C11/Swift data race against `audioRender`.
    let currentRateBits: Atomic<UInt64>
    /// Consumer-private PI clock-drift servo & Hermite boundary history
    /// (touched ONLY on `audioRender`, or during stopped `reset()`).
    var fracPos: Double = 0
    var piIntegral: Double = 0
    var primed = false
    var hasPrevFrame = false
    var yPrev = AudioPrevFrame8()

    init(
        samplesAddress: Int,
        frameCapacity: Int,
        maxChannels: Int,
        channels: Int,
        targetDepthFrames: Int,
        driftResamplingEnabled: Bool
    ) {
        self.samplesAddress = samplesAddress
        self.frameCapacity = frameCapacity
        frameMask = frameCapacity - 1
        self.maxChannels = maxChannels
        self.channels = channels
        self.targetDepthFrames = targetDepthFrames
        self.driftResamplingEnabled = driftResamplingEnabled
        writeFrame = Atomic<Int>(0)
        overrunFrames = Atomic<Int>(0)
        readFrame = Atomic<Int>(0)
        underrunFrames = Atomic<Int>(0)
        localMuted = Atomic<Int>(0)
        currentRateBits = Atomic<UInt64>(Double(1.0).bitPattern)
    }
}

/// Clamps the PI drift resampling rate strictly within +/-0.5% (`0.995...1.005`),
/// keeping pitch shifts completely inaudible while tracking up to 5,000 ppm skew.
private let audioDriftRateMin = 0.995
private let audioDriftRateMax = 1.005
private let audioDriftBypassEpsilon = 0.00005
private let audioDriftKp = 0.08
private let audioDriftKi = 0.002
private let audioDriftIntegralLimit = 0.004
private let audioSampleRateHz = 48000.0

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
    let channels = storage.pointee.channels
    guard channels > 0 else { return 0 }

    let read = storage.pointee.readFrame.load(ordering: .relaxed)
    let write = storage.pointee.writeFrame.load(ordering: .acquiring)
    let available = max(write &- read, 0)

    let framesRead: Int = if storage.pointee.driftResamplingEnabled {
        audioRingReadWithPiDrift(
            storage: storage,
            base: base,
            channels: channels,
            read: read,
            available: available,
            into: destination,
            frameCount: frameCount
        )
    } else {
        audioRingReadDirect(
            storage: storage,
            base: base,
            channels: channels,
            read: read,
            available: available,
            into: destination,
            frameCount: frameCount
        )
    }
    if storage.pointee.localMuted.load(ordering: .relaxed) != 0 {
        destination.update(repeating: 0, count: frameCount * channels)
    }
    return framesRead
}

private func audioRingReadDirect(
    storage: UnsafeMutablePointer<AudioRingStorage>,
    base: UnsafeMutablePointer<Float>,
    channels: Int,
    read: Int,
    available: Int,
    into destination: UnsafeMutablePointer<Float>,
    frameCount: Int
) -> Int {
    let capacity = storage.pointee.frameCapacity
    let mask = storage.pointee.frameMask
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
        let lastIdx = (read &+ toRead &- 1) & mask
        storage.pointee.yPrev = AudioPrevFrame8(from: base.advanced(by: lastIdx * channels), channels: channels)
        storage.pointee.hasPrevFrame = true
        storage.pointee.readFrame.store(read &+ toRead, ordering: .releasing)
    }
    if toRead < frameCount {
        let missingFrames = frameCount - toRead
        let silenceStart = destination.advanced(by: toRead * channels)
        silenceStart.update(repeating: 0, count: missingFrames * channels)
        storage.pointee.underrunFrames.wrappingAdd(missingFrames, ordering: .relaxed)
        storage.pointee.hasPrevFrame = false
    }
    return toRead
}

private func audioRingReadWithPiDrift(
    storage: UnsafeMutablePointer<AudioRingStorage>,
    base: UnsafeMutablePointer<Float>,
    channels: Int,
    read: Int,
    available: Int,
    into destination: UnsafeMutablePointer<Float>,
    frameCount: Int
) -> Int {
    let target = storage.pointee.targetDepthFrames
    if !storage.pointee.primed {
        guard available >= target else {
            destination.update(repeating: 0, count: frameCount * channels)
            storage.pointee.underrunFrames.wrappingAdd(frameCount, ordering: .relaxed)
            return 0
        }
        storage.pointee.primed = true
    }

    let rate = updatePiResampleRate(storage: storage, available: available, target: target, frameCount: frameCount)
    let frac = storage.pointee.fracPos
    if abs(rate - 1.0) < audioDriftBypassEpsilon, frac < 1e-6, available >= frameCount {
        return audioRingReadDirect(
            storage: storage,
            base: base,
            channels: channels,
            read: read,
            available: available,
            into: destination,
            frameCount: frameCount
        )
    }

    return resampleHermiteFromRing(
        storage: storage,
        base: base,
        channels: channels,
        read: read,
        available: available,
        rate: rate,
        into: destination,
        frameCount: frameCount
    )
}

private func updatePiResampleRate(
    storage: UnsafeMutablePointer<AudioRingStorage>,
    available: Int,
    target: Int,
    frameCount: Int
) -> Double {
    let dt = Double(frameCount) / audioSampleRateHz
    let errorSeconds = (Double(available) - Double(target)) / audioSampleRateHz
    var integral = storage.pointee.piIntegral + errorSeconds * dt * audioDriftKi
    if integral > audioDriftIntegralLimit {
        integral = audioDriftIntegralLimit
    } else if integral < -audioDriftIntegralLimit {
        integral = -audioDriftIntegralLimit
    }
    storage.pointee.piIntegral = integral
    var rate = 1.0 + errorSeconds * audioDriftKp + integral
    if rate < audioDriftRateMin {
        rate = audioDriftRateMin
    } else if rate > audioDriftRateMax {
        rate = audioDriftRateMax
    }
    storage.pointee.currentRateBits.store(rate.bitPattern, ordering: .relaxed)
    return rate
}

private func resampleHermiteFromRing(
    storage: UnsafeMutablePointer<AudioRingStorage>,
    base: UnsafeMutablePointer<Float>,
    channels: Int,
    read: Int,
    available: Int,
    rate: Double,
    into destination: UnsafeMutablePointer<Float>,
    frameCount: Int
) -> Int {
    let mask = storage.pointee.frameMask
    var pos = storage.pointee.fracPos
    var produced = 0
    while produced < frameCount {
        let baseOffset = Int(pos)
        if baseOffset + 1 >= available {
            break
        }
        interpolateHermiteFrame(
            storage: storage,
            base: base,
            read: read,
            available: available,
            baseOffset: baseOffset,
            mu: Float(pos - Double(baseOffset)),
            destination: destination.advanced(by: produced * channels)
        )
        pos += rate
        produced += 1
    }

    let consumedInt = min(Int(pos), available)
    storage.pointee.fracPos = max(0, pos - Double(consumedInt))
    if consumedInt > 0 {
        let lastIdx = (read &+ consumedInt &- 1) & mask
        storage.pointee.yPrev = AudioPrevFrame8(from: base.advanced(by: lastIdx * channels), channels: channels)
        storage.pointee.hasPrevFrame = true
        storage.pointee.readFrame.store(read &+ consumedInt, ordering: .releasing)
    }
    if produced < frameCount {
        let missing = frameCount - produced
        destination.advanced(by: produced * channels).update(repeating: 0, count: missing * channels)
        storage.pointee.underrunFrames.wrappingAdd(missing, ordering: .relaxed)
        storage.pointee.primed = false
        storage.pointee.hasPrevFrame = false
        storage.pointee.fracPos = 0
    }
    return produced
}

private func interpolateHermiteFrame(
    storage: UnsafeMutablePointer<AudioRingStorage>,
    base: UnsafeMutablePointer<Float>,
    read: Int,
    available: Int,
    baseOffset: Int,
    mu: Float,
    destination: UnsafeMutablePointer<Float>
) {
    let channels = storage.pointee.channels
    let mask = storage.pointee.frameMask
    let hasPrev = storage.pointee.hasPrevFrame
    let mu2 = mu * mu
    let mu3 = mu2 * mu
    let i0 = (read &+ max(baseOffset - 1, 0)) & mask
    let i1 = (read &+ baseOffset) & mask
    let i2 = (read &+ min(baseOffset + 1, available - 1)) & mask
    let i3 = (read &+ min(baseOffset + 2, available - 1)) & mask
    var ch = 0
    while ch < channels {
        let y0 = (baseOffset == 0 && hasPrev) ? storage.pointee.yPrev.channel(ch) : base[i0 * channels + ch]
        let y1 = base[i1 * channels + ch]
        let y2 = base[i2 * channels + ch]
        let y3 = base[i3 * channels + ch]
        let a0 = -0.5 * y0 + 1.5 * y1 - 1.5 * y2 + 0.5 * y3
        let a1 = y0 - 2.5 * y1 + 2.0 * y2 - 0.5 * y3
        let a2 = -0.5 * y0 + 0.5 * y2
        destination[ch] = ((a0 * mu3) + (a1 * mu2) + (a2 * mu) + y1)
        ch += 1
    }
}

/// Lock-free single-producer, single-consumer (SPSC) ring buffer for 48 kHz
/// interleaved Float32 PCM frames (stereo 2.0, 5.1 surround, or 7.1 surround)
/// with 128-byte cache-line padding and optional adaptive PI clock-drift resampling.
package final class AudioRingBuffer: Sendable {

    package static let channels = 2
    package static let maxSupportedChannels = 8
    package static let defaultFrameCapacity = 8192
    package static let defaultTargetDepthFrames = 432

    private let storageAddress: Int

    package init(
        frameCapacity: Int = AudioRingBuffer.defaultFrameCapacity,
        channels: Int = AudioRingBuffer.channels,
        driftResamplingEnabled: Bool = false,
        targetDepthFrames: Int = AudioRingBuffer.defaultTargetDepthFrames
    ) {
        let safeChannels = max(1, min(channels, Self.maxSupportedChannels))
        let maxCh = Self.maxSupportedChannels
        let clamped = max(frameCapacity, 512)
        var powerOfTwo = 1
        while powerOfTwo < clamped {
            powerOfTwo <<= 1
        }
        let sampleCount = powerOfTwo * maxCh
        let samplePtr = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
        samplePtr.initialize(repeating: 0, count: sampleCount)
        let headerPtr = UnsafeMutablePointer<AudioRingStorage>.allocate(capacity: 1)
        headerPtr.initialize(to: AudioRingStorage(
            samplesAddress: Int(bitPattern: samplePtr),
            frameCapacity: powerOfTwo,
            maxChannels: maxCh,
            channels: safeChannels,
            targetDepthFrames: min(max(targetDepthFrames, 120), powerOfTwo / 2),
            driftResamplingEnabled: driftResamplingEnabled
        ))
        storageAddress = Int(bitPattern: headerPtr)
    }

    deinit {
        if let headerPtr = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) {
            let sampleCount = headerPtr.pointee.frameCapacity * headerPtr.pointee.maxChannels
            if let samplePtr = UnsafeMutablePointer<Float>(bitPattern: headerPtr.pointee.samplesAddress) {
                samplePtr.deinitialize(count: sampleCount)
                samplePtr.deallocate()
            }
            headerPtr.deinitialize(count: 1)
            headerPtr.deallocate()
        }
    }

    package var channelCount: Int {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return Self.channels }
        return storage.pointee.channels
    }

    /// Raw pointer to `AudioRingStorage` handed directly to RemoteIO's `inputProcRefCon`.
    package var rawStoragePointer: UnsafeMutableRawPointer? {
        UnsafeMutableRawPointer(bitPattern: storageAddress)
    }

    package var bufferedFrames: Int {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return 0 }
        let write = storage.pointee.writeFrame.load(ordering: .acquiring)
        let read = storage.pointee.readFrame.load(ordering: .acquiring)
        return max(write &- read, 0)
    }

    /// Current adaptive PI resampling rate (1.0 when steady or disabled), read lock-free.
    package var currentDriftRate: Double {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return 1.0 }
        return Double(bitPattern: storage.pointee.currentRateBits.load(ordering: .relaxed))
    }

    package var totalUnderrunFrames: Int {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return 0 }
        return storage.pointee.underrunFrames.load(ordering: .relaxed)
    }

    package var totalOverrunFrames: Int {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return 0 }
        return storage.pointee.overrunFrames.load(ordering: .relaxed)
    }

    package var targetDepthFrames: Int {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else {
            return Self.defaultTargetDepthFrames
        }
        return storage.pointee.targetDepthFrames
    }

    package var isLocalMuted: Bool {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return false }
        return storage.pointee.localMuted.load(ordering: .relaxed) != 0
    }

    package func setLocalMuted(_ muted: Bool) {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return }
        storage.pointee.localMuted.store(muted ? 1 : 0, ordering: .relaxed)
    }

    /// Reconfigures active channel stride while both producer and consumer are stopped.
    package func reconfigure(channels: Int) {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return }
        storage.pointee.channels = max(1, min(channels, storage.pointee.maxChannels))
        reset()
    }

    /// Resets read/write indices and PI servo state when the audio unit is stopped.
    package func reset() {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return }
        storage.pointee.writeFrame.store(0, ordering: .releasing)
        storage.pointee.readFrame.store(0, ordering: .releasing)
        storage.pointee.fracPos = 0
        storage.pointee.piIntegral = 0
        storage.pointee.currentRateBits.store(Double(1.0).bitPattern, ordering: .relaxed)
        storage.pointee.primed = false
        storage.pointee.hasPrevFrame = false
        storage.pointee.yPrev = AudioPrevFrame8()
    }

    @discardableResult
    package func writeInterleavedFloat32(_ source: UnsafePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0,
              let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress),
              let base = UnsafeMutablePointer<Float>(bitPattern: storage.pointee.samplesAddress) else { return 0 }
        let capacity = storage.pointee.frameCapacity
        let mask = storage.pointee.frameMask
        let channels = storage.pointee.channels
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
        let dstFirst = base.advanced(by: startFrame * channels)
        dstFirst.update(from: source, count: firstPart * channels)
        if secondPart > 0 {
            let srcSecond = source.advanced(by: firstPart * channels)
            base.update(from: srcSecond, count: secondPart * channels)
        }
        storage.pointee.writeFrame.store(write &+ toWrite, ordering: .releasing)
        return toWrite
    }

    @discardableResult
    package func readInterleavedFloat32(into destination: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        guard let storage = UnsafeMutablePointer<AudioRingStorage>(bitPattern: storageAddress) else { return 0 }
        return audioRingReadInterleavedFloat32(storage, into: destination, frameCount: frameCount)
    }
}
