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

    final class OutputDeviceInfoBox: Sendable {
        let portName: String
        let maxChannels: Int

        init(portName: String = "", maxChannels: Int = 2) {
            self.portName = portName
            self.maxChannels = maxChannels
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
    let outputDeviceBox = WaitFreeBox(OutputDeviceInfoBox(), name: "screen.audioOutputDevice")
    let inputChannelsWord: Atomic<Int>
    let outputChannelsWord: Atomic<Int>
    let hardwareBurstFramesWord = Atomic<Int>(240)
    let isForegroundStream = Atomic<Bool>(true)
    let unitPlaying = Atomic<Bool>(false)
    let producerState = Atomic<Int>(ProducerState.closed)
    let controlEpoch = Atomic<Int>(0)
    let running = Atomic<Bool>(false)
    private let everStarted = Atomic<Bool>(false)
    private let producerDrainReadFd: Int32
    private let producerDrainWriteFd: Int32
    let downmixScratchAddress: Int
    let downmixScratchCapacityFrames = 480
    static let downmixScratchMaxChannels = 6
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
        let scratchSamples = downmixScratchCapacityFrames * Self.downmixScratchMaxChannels
        let scratchPtr = UnsafeMutablePointer<Float>.allocate(capacity: scratchSamples)
        scratchPtr.initialize(repeating: 0, count: scratchSamples)
        downmixScratchAddress = Int(bitPattern: scratchPtr)
        self.onSystemAudioStop = onSystemAudioStop
        let (readFd, writeFd) = openNonBlockingWakePipe()
        producerDrainReadFd = readFd
        producerDrainWriteFd = writeFd
    }

    deinit {
        running.store(false, ordering: .releasing)
        controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
        if everStarted.load(ordering: .acquiring) {
            performStopOnControlThread()
        }
        if let scratchPtr = UnsafeMutablePointer<Float>(bitPattern: downmixScratchAddress) {
            scratchPtr.deinitialize(count: downmixScratchCapacityFrames * Self.downmixScratchMaxChannels)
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
        running.load(ordering: .acquiring)
    }

    package var isProducerPaused: Bool {
        producerState.load(ordering: .acquiring) != ProducerState.open
    }

    package var isLocalMuted: Bool {
        ring.isLocalMuted
    }

    package func setLocalMuted(_ muted: Bool) {
        ring.setLocalMuted(muted)
    }

    package func setForegroundStream(_ foreground: Bool) {
        isForegroundStream.store(foreground, ordering: .releasing)
    }

    /// Lock-free producer write into `ring`, rejecting channel mismatches
    /// (`APP-EDGE-09`) and folding `8 -> 6`, `8 -> 2`, `6 -> 2` cleanly (`APP-EDGE-08`).
    /// Zero locks, zero allocations, zero spin.
    @discardableResult
    package func writeInterleavedFloat32(
        _ source: UnsafePointer<Float>,
        frameCount: Int,
        inputChannels: Int? = nil
    ) -> Int {
        let (exchanged, _) = producerState.compareExchange(
            expected: ProducerState.open,
            desired: ProducerState.writing,
            ordering: .acquiring
        )
        guard exchanged else { return 0 }
        let inCh = inputChannelsWord.load(ordering: .acquiring)
        let outCh = outputChannelsWord.load(ordering: .acquiring)
        let written: Int = if let provided = inputChannels, provided != inCh {
            0
        } else if inCh == outCh {
            ring.writeInterleavedFloat32(source, frameCount: frameCount)
        } else if (inCh == 8 && outCh == 6) || (inCh > 2 && outCh == 2) {
            writeDownmixed(source, frameCount: frameCount, inputChannels: inCh, outputChannels: outCh)
        } else {
            0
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
}

package extension ScreenAudioPlayer {
    @discardableResult
    func start(channels: Int? = nil, enableHardwareOutput: Bool = true) -> Bool {
        everStarted.store(true, ordering: .releasing)
        let desired = Self.sanitizedChannels(channels ?? activeChannels)
        let epoch = controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
        let outcome = StartOutcomeLatch()
        runSerializedOnControlQueue {
            let started = self.performStart(
                channels: desired,
                enableHardwareOutput: enableHardwareOutput,
                expectedEpoch: epoch
            )
            outcome.started.store(started, ordering: .releasing)
        }
        return outcome.started.load(ordering: .acquiring)
    }

    func startAsync(channels: Int? = nil, enableHardwareOutput: Bool = true) {
        everStarted.store(true, ordering: .releasing)
        let desired = Self.sanitizedChannels(channels ?? activeChannels)
        let epoch = controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
        running.store(true, ordering: .releasing)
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
            running.store(true, ordering: .releasing)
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
        running.store(false, ordering: .releasing)
        onSystemAudioStop()
    }

    func stop() {
        running.store(false, ordering: .releasing)
        controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
        guard everStarted.load(ordering: .acquiring) else {
            ring.reset()
            return
        }
        runSerializedOnControlQueue {
            self.performStopOnControlThread()
        }
    }

    func stopAsync() {
        running.store(false, ordering: .releasing)
        controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
        screenAudioControlQueue.async {
            self.performStopOnControlThread()
        }
    }

    internal func performStopOnControlThread() {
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
            running.store(false, ordering: .releasing)
            return false
        }
        if enableHardwareOutput, !startAudioOutputUnlocked(requestedChannels: channels, expectedEpoch: expectedEpoch) {
            running.store(false, ordering: .releasing)
            return false
        }
        running.store(true, ordering: .releasing)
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

private final class StartOutcomeLatch: Sendable {
    let started = Atomic<Bool>(false)
}

private let screenAudioControlQueueKey = DispatchSpecificKey<UInt8>()
let screenAudioControlQueue: DispatchQueue = {
    let queue = DispatchQueue(label: "com.tinkernorth.dish.screen.audioControl", qos: .userInitiated)
    queue.setSpecific(key: screenAudioControlQueueKey, value: 1)
    return queue
}()
