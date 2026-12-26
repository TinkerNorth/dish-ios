// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import AVFoundation
import Darwin
import DishCore
import Foundation
import Synchronization

/// Real-time RemoteIO render callback pulling 48 kHz stereo Float32 frames
/// directly from raw POD `AudioRingStorage` with ZERO locks, ZERO heap
/// allocations, ZERO Swift ARC retain/release, and ZERO Objective-C calls.
private func screenAudioRenderCallback(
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
    let bytesPerFrame = UInt64(AudioRingBuffer.channels * MemoryLayout<Float>.size)
    let requiredBytes = UInt64(inNumberFrames) * bytesPerFrame
    guard let rawPtr = buffer.mData, UInt64(buffer.mDataByteSize) >= requiredBytes else { return noErr }
    let storage = inRefCon.assumingMemoryBound(to: AudioRingStorage.self)
    let floatPtr = rawPtr.assumingMemoryBound(to: Float.self)
    audioRingReadInterleavedFloat32(storage, into: floatPtr, frameCount: Int(inNumberFrames))
    return noErr
}

/// Protocol 6 low-latency 5 ms Opus audio output built on pure Apple
/// `AudioToolbox` (RemoteIO `AudioUnit`) and `AVAudioSession`.
///
/// - Producer path (`writeInterleavedFloat32`): called on `ThreadRole.mediaReceive`
///   by `Opus5msDecoder`, gated by a lock-free atomic state (`producerState`) so
///   `stop()` / `start()` can drain an active write without locks or spin-yields.
/// - Render path (`screenAudioRenderCallback`): runs on CoreAudio's real-time
///   render thread, pulling from raw POD `AudioRingStorage` with zero ARC/locks/allocs.
/// - Lifecycle path: guarded by `TrackedLock("screen.audioOutput")` and offloaded
///   via `stopAsync()` onto `audioControlQueue` so `@MainActor` never blocks on
///   `AudioOutputUnitStop` or `AVAudioSession.setActive(false)`.
package final class ScreenAudioPlayer: Sendable {

    private enum ProducerState {
        static let open = 0
        static let writing = 1
        static let closing = 2
        static let closed = 3
    }

    package let ring = AudioRingBuffer()
    private let outputState = TrackedLock(OutputState(), "screen.audioOutput")
    private let producerState = Atomic<Int>(ProducerState.closed)
    private let producerDrained = DispatchSemaphore(value: 0)
    private let running = AtomicBool(false)
    private let onSystemAudioStop: @Sendable () -> Void

    private struct OutputState: Sendable {
        /// Stored as opaque integer bitPattern so `OutputState` stays strictly
        /// `Sendable` without unchecked concurrency.
        var audioUnitAddress = 0
        var observers: [ObserverBox] = []
        var audioSessionActive = false
        var unitStarted = false
    }

    private final class ObserverBox: Sendable {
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

    package init(onSystemAudioStop: @escaping @Sendable () -> Void = {}) {
        self.onSystemAudioStop = onSystemAudioStop
    }

    deinit {
        stop()
    }

    package var isRunning: Bool {
        running.get()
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
        let written = ring.writeInterleavedFloat32(source, frameCount: frameCount)
        let (restored, _) = producerState.compareExchange(
            expected: ProducerState.writing,
            desired: ProducerState.open,
            ordering: .releasing
        )
        if !restored {
            producerState.store(ProducerState.closed, ordering: .releasing)
            producerDrained.signal()
        }
        return written
    }

    /// Starts (when `enableHardwareOutput` is true) `AVAudioSession` `.playback`
    /// and RemoteIO `AudioUnit`, resetting `ring` while both producer and
    /// consumer are halted. Returns `false` if audio output could not start.
    @discardableResult
    package func start(enableHardwareOutput: Bool = true) -> Bool {
        outputState.withLock { state in
            closeProducer()
            stopOutputLocked(&state)
            ring.reset()
            if enableHardwareOutput, !startAudioOutputLocked(&state) {
                running.set(false)
                return false
            }
            running.set(true)
            producerState.store(ProducerState.open, ordering: .releasing)
            return true
        }
    }

    /// Stops producer writes, halts RemoteIO playback, deactivates `AVAudioSession`,
    /// removes session observers, and clears `ring` with zero concurrent access.
    package func stop() {
        running.set(false)
        outputState.withLock { state in
            closeProducer()
            stopOutputLocked(&state)
            ring.reset()
        }
    }

    /// Non-blocking stop for `@MainActor` callers: halts producer writes right
    /// away and tears down RemoteIO + `AVAudioSession` on `screenAudioControlQueue`.
    package func stopAsync() {
        running.set(false)
        screenAudioControlQueue.async {
            self.stop()
        }
    }

    /// Test seam exercising the exact `screenAudioRenderCallback` function
    /// (including raw POD pointer access, bounds checks, and `ThreadRole.audioRender`).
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

    // MARK: - Producer Gate (Zero-Spin) & RemoteIO / AVAudioSession

    private func closeProducer() {
        while true {
            let current = producerState.load(ordering: .acquiring)
            switch current {
            case ProducerState.closed:
                return
            case ProducerState.open:
                let (closed, _) = producerState.compareExchange(
                    expected: ProducerState.open,
                    desired: ProducerState.closed,
                    ordering: .acquiringAndReleasing
                )
                if closed {
                    return
                }
            case ProducerState.writing:
                let (markedClosing, _) = producerState.compareExchange(
                    expected: ProducerState.writing,
                    desired: ProducerState.closing,
                    ordering: .acquiringAndReleasing
                )
                if markedClosing {
                    producerDrained.wait()
                    return
                }
            default:
                // Already closing on another control call; wait for completion.
                producerDrained.wait()
                return
            }
        }
    }

    private func stopOutputLocked(_ state: inout OutputState) {
        if let raw = UnsafeMutableRawPointer(bitPattern: state.audioUnitAddress) {
            let unit = AudioComponentInstance(raw)
            if state.unitStarted {
                AudioOutputUnitStop(unit)
            }
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            state.audioUnitAddress = 0
        }
        state.unitStarted = false
        if state.audioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            state.audioSessionActive = false
        }
        for box in state.observers {
            box.removeAndRelease()
        }
        state.observers = []
    }

    private func startAudioOutputLocked(_ state: inout OutputState) -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setPreferredSampleRate(Opus5msDecoder.sampleRate)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
        } catch {
            return false
        }
        guard let unit = buildRemoteIOUnit() else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return false
        }
        guard AudioOutputUnitStart(unit) == noErr else {
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return false
        }
        state.audioUnitAddress = Int(bitPattern: unit)
        state.unitStarted = true
        state.audioSessionActive = true
        state.observers = installSessionObservers()
        return true
    }

    private func buildRemoteIOUnit() -> AudioComponentInstance? {
        guard let storagePtr = ring.rawStoragePointer else { return nil }
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_RemoteIO,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else { return nil }
        var unit: AudioComponentInstance?
        guard AudioComponentInstanceNew(component, &unit) == noErr, let unit else { return nil }

        var streamFormat = Self.float32StereoFormat()
        let formatStatus = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            0,
            &streamFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        var callback = AURenderCallbackStruct(
            inputProc: screenAudioRenderCallback,
            inputProcRefCon: storagePtr
        )
        let callbackStatus = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &callback,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard formatStatus == noErr, callbackStatus == noErr, AudioUnitInitialize(unit) == noErr else {
            AudioComponentInstanceDispose(unit)
            return nil
        }
        return unit
    }

    private static func float32StereoFormat() -> AudioStreamBasicDescription {
        let bytesPerFrame = UInt32(Opus5msDecoder.channels * MemoryLayout<Float>.size)
        return AudioStreamBasicDescription(
            mSampleRate: Opus5msDecoder.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(Opus5msDecoder.channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
    }

    private func installSessionObservers() -> [ObserverBox] {
        let center = NotificationCenter.default
        let interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let player = self else { return }
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            screenAudioControlQueue.async {
                player.handleInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
            }
        }
        let routeChange = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let player = self else { return }
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            screenAudioControlQueue.async {
                player.handleRouteChange(reasonRaw: reasonRaw)
            }
        }
        return [ObserverBox(interruption), ObserverBox(routeChange)]
    }
}

private extension ScreenAudioPlayer {
    func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            pauseUnit()
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
            if options.contains(.shouldResume), running.get() {
                resumeUnit()
            } else if running.get() {
                stop()
                onSystemAudioStop()
            }
        @unknown default:
            break
        }
    }

    func handleRouteChange(reasonRaw: UInt?) {
        guard let reasonRaw, let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
        if reason == .oldDeviceUnavailable, running.get() {
            stop()
            onSystemAudioStop()
        }
    }

    func pauseUnit() {
        outputState.withLock { state in
            guard let raw = UnsafeMutableRawPointer(bitPattern: state.audioUnitAddress), state.unitStarted else { return }
            AudioOutputUnitStop(AudioComponentInstance(raw))
            state.unitStarted = false
        }
    }

    func resumeUnit() {
        outputState.withLock { state in
            guard let raw = UnsafeMutableRawPointer(bitPattern: state.audioUnitAddress), !state.unitStarted else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            if AudioOutputUnitStart(AudioComponentInstance(raw)) == noErr {
                state.unitStarted = true
            }
        }
    }
}

private let screenAudioControlQueue = DispatchQueue(label: "com.tinkernorth.dish.screen.audioControl", qos: .userInitiated)
