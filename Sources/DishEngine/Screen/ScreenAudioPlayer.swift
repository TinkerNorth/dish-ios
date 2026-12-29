// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import Darwin
import DishCore
import Foundation
import Synchronization

/// Real-time RemoteIO render callback pulling 48 kHz stereo Float32 frames
/// directly from raw POD `AudioRingStorage` with ZERO locks, ZERO heap
/// allocations, ZERO Swift ARC retain/release, and ZERO Objective-C calls.
func screenAudioRenderCallback(
    inRefCon: UnsafeMutableRawPointer,
    ioActionFlags _: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    inTimeStamp _: UnsafePointer<AudioTimeStamp>,
    inBusNumber _: UInt32,
    inNumberFrames: UInt32,
    ioData: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    #if LOCK_STATS
    ThreadRole.audioRender.enterThread()
    #endif
    guard let ioData, ioData.pointee.mNumberBuffers >= 1 else { return noErr }
    let buffer = ioData.pointee.mBuffers
    let storage = inRefCon.assumingMemoryBound(to: AudioRingStorage.self)
    let channels = max(storage.pointee.channels, 1)
    let bytesPerFrame = UInt64(channels * MemoryLayout<Float>.size)
    let requiredBytes = UInt64(inNumberFrames) * bytesPerFrame
    guard let rawPtr = buffer.mData, UInt64(buffer.mDataByteSize) >= requiredBytes else { return noErr }
    let floatPtr = rawPtr.assumingMemoryBound(to: Float.self)
    audioRingReadInterleavedFloat32(storage, into: floatPtr, frameCount: Int(inNumberFrames))
    return noErr
}

/// Protocol 6 low-latency 5 ms Opus audio output built on pure Apple
/// `AudioToolbox` (RemoteIO `AudioUnit`) and `AVAudioSession`.
///
/// - Producer path (`writeInterleavedFloat32`): called on `ThreadRole.mediaReceive`
///   by `Opus5msDecoder`, gated by a lock-free atomic state (`producerState`) and
///   a lifetime-owned wake pipe so `stop()` / `start()` drain an active write
///   with ZERO locks, ZERO `DispatchSemaphore`, and ZERO spin-yields.
/// - Render path (`screenAudioRenderCallback`): runs on CoreAudio's real-time
///   render thread, pulling from raw POD `AudioRingStorage` with zero ARC/locks/allocs.
/// - Lifecycle path: serialized on `screenAudioControlQueue`; `TrackedLock("screen.audioOutput")`
///   only swaps in-memory handles/flags and is NEVER held across `producerDrain`
///   waits, `AudioOutputUnit*`, or `AVAudioSession` XPC IPC.
package final class ScreenAudioPlayer: Sendable {

    static let retryBackoffMs: [Int] = [100, 250, 500, 1000, 2000]

    enum ProducerState {
        static let open = 0
        static let writing = 1
        static let closing = 2
        static let closed = 3
    }

    struct OutputState: Sendable {
        var audioUnitAddress = 0
        var observers: [ObserverBox] = []
        var audioSessionActive = false
        var unitStarted = false
    }

    final class ObserverBox: Sendable {
        let tokenAddress: Int

        init(_ token: NSObjectProtocol) {
            tokenAddress = Int(bitPattern: Unmanaged.passRetained(token as AnyObject).toOpaque())
        }

        func removeAndRelease() {
            guard let ptr = UnsafeRawPointer(bitPattern: tokenAddress) else { return }
            let object = Unmanaged<AnyObject>.fromOpaque(ptr).takeRetainedValue()
            NotificationCenter.default.removeObserver(object)
        }
    }

    package let ring: AudioRingBuffer
    package var activeChannels: Int {
        inputChannelsWord.load(ordering: .acquiring)
    }

    package var hardwareOutputChannels: Int {
        outputChannelsWord.load(ordering: .acquiring)
    }

    let outputState = TrackedLock(OutputState(), "screen.audioOutput")
    let inputChannelsWord: Atomic<Int>
    let outputChannelsWord: Atomic<Int>
    let hardwareBurstFramesWord = Atomic<Int>(240)
    let unitPlaying = AtomicBool(false)
    let producerState = Atomic<Int>(ProducerState.closed)
    let controlEpoch = Atomic<Int>(0)
    let running = AtomicBool(false)
    private let everStarted = AtomicBool(false)
    private let producerDrainReadFd: Int32
    private let producerDrainWriteFd: Int32
    private let downmixScratchAddress: Int
    private let downmixScratchCapacityFrames = 480
    let onSystemAudioStop: @Sendable () -> Void

    package init(
        channels: Int = AudioRingBuffer.channels,
        driftResamplingEnabled: Bool = true,
        onSystemAudioStop: @escaping @Sendable () -> Void = {}
    ) {
        let safeChannels = Self.sanitizedChannels(channels)
        inputChannelsWord = Atomic<Int>(safeChannels)
        outputChannelsWord = Atomic<Int>(safeChannels)
        ring = AudioRingBuffer(channels: safeChannels, driftResamplingEnabled: driftResamplingEnabled)
        let scratchPtr = UnsafeMutablePointer<Float>.allocate(capacity: 480 * 2)
        scratchPtr.initialize(repeating: 0, count: 480 * 2)
        downmixScratchAddress = Int(bitPattern: scratchPtr)
        self.onSystemAudioStop = onSystemAudioStop
        let (readFd, writeFd) = openNonBlockingWakePipe()
        producerDrainReadFd = readFd
        producerDrainWriteFd = writeFd
    }

    deinit {
        running.set(false)
        controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
        if everStarted.get() {
            performStopOnControlThread()
        }
        if let scratchPtr = UnsafeMutablePointer<Float>(bitPattern: downmixScratchAddress) {
            scratchPtr.deinitialize(count: downmixScratchCapacityFrames * 2)
            scratchPtr.deallocate()
        }
        if producerDrainWriteFd >= 0 {
            Darwin.close(producerDrainWriteFd)
        }
        if producerDrainReadFd >= 0 {
            Darwin.close(producerDrainReadFd)
        }
    }

    static func sanitizedChannels(_ channels: Int) -> Int {
        (channels == 6 || channels == 8) ? channels : AudioRingBuffer.channels
    }

    package var isRunning: Bool {
        running.get()
    }

    package var isLocalMuted: Bool {
        ring.isLocalMuted
    }

    package func setLocalMuted(_ muted: Bool) {
        ring.setLocalMuted(muted)
    }

    /// Lock-free health snapshot for 2 Hz UI / diagnostics (zero locks, zero XPC).
    package func healthSnapshot() -> AudioHealthMetrics {
        AudioHealthMetrics(
            isRunning: running.get(),
            isPlaying: unitPlaying.get(),
            locallyMuted: ring.isLocalMuted,
            channels: activeChannels,
            hardwareOutputChannels: hardwareOutputChannels,
            bufferedFrames: ring.bufferedFrames,
            targetDepthFrames: ring.targetDepthFrames,
            underrunFrames: ring.totalUnderrunFrames,
            overrunFrames: ring.totalOverrunFrames,
            hardwareBurstFrames: hardwareBurstFramesWord.load(ordering: .relaxed),
            driftRate: ring.currentDriftRate
        )
    }

    /// Lock-free producer write into `ring`, rejected cleanly when the player
    /// is stopped or resetting so `AudioRingBuffer.reset()` never races an
    /// active `mediaReceive` write. Zero locks, zero allocations, zero spin.
    @discardableResult
    package func writeInterleavedFloat32(_ source: UnsafePointer<Float>, frameCount: Int) -> Int {
        let (exchanged, _) = producerState.compareExchange(
            expected: ProducerState.open,
            desired: ProducerState.writing,
            ordering: .acquiring
        )
        guard exchanged else { return 0 }
        let inCh = inputChannelsWord.load(ordering: .relaxed)
        let outCh = outputChannelsWord.load(ordering: .relaxed)
        let written: Int = if inCh > 2, outCh == 2 {
            writeDownmixedStereo(source, frameCount: frameCount, inputChannels: inCh)
        } else {
            ring.writeInterleavedFloat32(source, frameCount: frameCount)
        }
        let (restored, _) = producerState.compareExchange(
            expected: ProducerState.writing,
            desired: ProducerState.open,
            ordering: .releasing
        )
        if !restored {
            producerState.store(ProducerState.closed, ordering: .sequentiallyConsistent)
            signalProducerDrained()
        }
        return written
    }

    /// ITU-R BS.775 stereo fold-down (`FL + 0.7071*FC + 0.7071*RL (+ 0.7071*SL)`)
    /// from CoreAudio MPEG 5.1/7.1 layout when hardware output is stereo.
    private func writeDownmixedStereo(_ source: UnsafePointer<Float>, frameCount: Int, inputChannels: Int) -> Int {
        guard let scratch = UnsafeMutablePointer<Float>(bitPattern: downmixScratchAddress) else { return 0 }
        let gain: Float = 0.70710678
        var remaining = frameCount
        var offset = 0
        var totalWritten = 0
        while remaining > 0 {
            let chunk = min(remaining, downmixScratchCapacityFrames)
            var frame = 0
            while frame < chunk {
                let srcIdx = (offset + frame) * inputChannels
                let fl = source[srcIdx]
                let fr = source[srcIdx + 1]
                let fc = source[srcIdx + 2]
                let rl = source[srcIdx + 4]
                let rr = source[srcIdx + 5]
                var leftSample = fl + gain * fc + gain * rl
                var rightSample = fr + gain * fc + gain * rr
                if inputChannels == 8 {
                    leftSample += gain * source[srcIdx + 6]
                    rightSample += gain * source[srcIdx + 7]
                }
                scratch[frame * 2] = max(-1.0, min(1.0, leftSample))
                scratch[frame * 2 + 1] = max(-1.0, min(1.0, rightSample))
                frame += 1
            }
            totalWritten += ring.writeInterleavedFloat32(scratch, frameCount: chunk)
            offset += chunk
            remaining -= chunk
        }
        return totalWritten
    }

    @discardableResult
    package func start(channels: Int? = nil, enableHardwareOutput: Bool = true) -> Bool {
        everStarted.set(true)
        let desired = Self.sanitizedChannels(channels ?? activeChannels)
        let epoch = controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
        let outcome = AtomicBool(false)
        runSerializedOnControlQueue {
            let started = self.performStart(
                channels: desired,
                enableHardwareOutput: enableHardwareOutput,
                expectedEpoch: epoch
            )
            outcome.set(started)
        }
        return outcome.get()
    }

    package func startAsync(channels: Int? = nil, enableHardwareOutput: Bool = true) {
        everStarted.set(true)
        let desired = Self.sanitizedChannels(channels ?? activeChannels)
        let epoch = controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
        running.set(true)
        screenAudioControlQueue.async {
            self.startWithBoundedRetry(
                channels: desired,
                enableHardwareOutput: enableHardwareOutput,
                expectedEpoch: epoch,
                retryStep: 0
            )
        }
    }

    private func startWithBoundedRetry(
        channels: Int,
        enableHardwareOutput: Bool,
        expectedEpoch: Int,
        retryStep: Int
    ) {
        guard controlEpoch.load(ordering: .acquiring) == expectedEpoch else { return }
        if performStart(channels: channels, enableHardwareOutput: enableHardwareOutput, expectedEpoch: expectedEpoch) {
            return
        }
        guard controlEpoch.load(ordering: .acquiring) == expectedEpoch else { return }
        if enableHardwareOutput, retryStep < Self.retryBackoffMs.count {
            running.set(true)
            let delayMs = Self.retryBackoffMs[retryStep]
            screenAudioControlQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                self?.startWithBoundedRetry(
                    channels: channels,
                    enableHardwareOutput: enableHardwareOutput,
                    expectedEpoch: expectedEpoch,
                    retryStep: retryStep + 1
                )
            }
            return
        }
        running.set(false)
        onSystemAudioStop()
    }

    package func stop() {
        running.set(false)
        controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
        guard everStarted.get() else {
            ring.reset()
            return
        }
        runSerializedOnControlQueue {
            self.performStopOnControlThread()
        }
    }

    package func stopAsync() {
        running.set(false)
        controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
        screenAudioControlQueue.async {
            self.performStopOnControlThread()
        }
    }

    package static func invokeRenderCallbackForTesting(
        ring: AudioRingBuffer,
        frameCount: UInt32,
        bufferList: UnsafeMutablePointer<AudioBufferList>?
    ) -> OSStatus {
        guard let storagePtr = ring.rawStoragePointer else { return kAudioUnitErr_Uninitialized }
        var flags = AudioUnitRenderActionFlags()
        var timestamp = AudioTimeStamp()
        return screenAudioRenderCallback(
            inRefCon: storagePtr,
            ioActionFlags: &flags,
            inTimeStamp: &timestamp,
            inBusNumber: 0,
            inNumberFrames: frameCount,
            ioData: bufferList
        )
    }

    func performStopOnControlThread() {
        closeProducer()
        teardownOutputUnlocked()
        ring.reset()
    }

    private func runSerializedOnControlQueue(_ work: @escaping @Sendable () -> Void) {
        if DispatchQueue.getSpecific(key: screenAudioControlQueueKey) != nil {
            work()
            return
        }
        let done = DispatchGroup()
        done.enter()
        screenAudioControlQueue.async {
            work()
            done.leave()
        }
        blockingRegion("screen.audioControlWait")
        done.wait()
    }

    private func performStart(channels: Int, enableHardwareOutput: Bool, expectedEpoch: Int) -> Bool {
        closeProducer()
        teardownOutputUnlocked()
        inputChannelsWord.store(channels, ordering: .releasing)
        outputChannelsWord.store(channels, ordering: .releasing)
        ring.reconfigure(channels: channels)
        guard controlEpoch.load(ordering: .acquiring) == expectedEpoch else {
            running.set(false)
            return false
        }
        if enableHardwareOutput, !startAudioOutputUnlocked(requestedChannels: channels, expectedEpoch: expectedEpoch) {
            running.set(false)
            return false
        }
        running.set(true)
        producerState.store(ProducerState.open, ordering: .releasing)
        return true
    }
}

extension ScreenAudioPlayer {
    private func signalProducerDrained() {
        guard producerDrainWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(producerDrainWriteFd, &byte, 1)
    }

    private func drainProducerWakePipe() {
        guard producerDrainReadFd >= 0 else { return }
        withUnsafeTemporaryAllocation(byteCount: 32, alignment: 1) { scratch in
            guard let base = scratch.baseAddress else { return }
            while Darwin.read(producerDrainReadFd, base, 32) > 0 {}
        }
    }

    func closeProducer() {
        while true {
            let current = producerState.load(ordering: .sequentiallyConsistent)
            switch current {
            case ProducerState.closed:
                drainProducerWakePipe()
                return
            case ProducerState.open:
                let (closed, _) = producerState.compareExchange(
                    expected: ProducerState.open,
                    desired: ProducerState.closed,
                    ordering: .sequentiallyConsistent
                )
                if closed {
                    drainProducerWakePipe()
                    return
                }
            case ProducerState.writing:
                let (markedClosing, _) = producerState.compareExchange(
                    expected: ProducerState.writing,
                    desired: ProducerState.closing,
                    ordering: .sequentiallyConsistent
                )
                if markedClosing {
                    waitUntilProducerClosed()
                    return
                }
            default:
                waitUntilProducerClosed()
                return
            }
        }
    }

    private func waitUntilProducerClosed() {
        while producerState.load(ordering: .sequentiallyConsistent) != ProducerState.closed {
            guard producerDrainReadFd >= 0 else { continue }
            var pfd = pollfd(fd: producerDrainReadFd, events: Int16(POLLIN), revents: 0)
            blockingRegion("screen.audioDrain")
            _ = Darwin.poll(&pfd, 1, 20)
            drainProducerWakePipe()
        }
    }
}

private let screenAudioControlQueueKey = DispatchSpecificKey<UInt8>()
let screenAudioControlQueue: DispatchQueue = {
    let queue = DispatchQueue(label: "com.tinkernorth.dish.screen.audioControl", qos: .userInitiated)
    queue.setSpecific(key: screenAudioControlQueueKey, value: 1)
    return queue
}()
