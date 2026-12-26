// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import AVFoundation
import Darwin
import DishCore
import Foundation
import Synchronization

/// Real-time RemoteIO render callback pulling 48 kHz stereo Float32 frames
/// directly from `AudioRingBuffer` with zero locks, zero allocations, and zero
/// Swift/Objective-C runtime calls.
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
    let ring = Unmanaged<AudioRingBuffer>.fromOpaque(inRefCon).takeUnretainedValue()
    let floatPtr = rawPtr.assumingMemoryBound(to: Float.self)
    ring.readInterleavedFloat32(into: floatPtr, frameCount: Int(inNumberFrames))
    return noErr
}

/// Protocol 6 low-latency 5 ms Opus audio output built on pure Apple
/// `AudioToolbox` (RemoteIO `AudioUnit`) and `AVAudioSession`.
///
/// - Producer path (`writeInterleavedFloat32`): called on `ThreadRole.mediaReceive`
///   by `Opus5msDecoder`, gated by a lock-free atomic state (`producerState`) so
///   `stop()` / `start()` can drain any active write before resetting
///   `AudioRingBuffer` without taking a lock on the hot thread.
/// - Render path (`screenAudioRenderCallback`): runs on CoreAudio's real-time
///   render thread, pulling from `AudioRingBuffer` with zero locks.
/// - Session path (`AVAudioSession`): configures `.playback` with 5 ms I/O
///   buffer, pauses/resumes on transient interruptions, and notifies
///   `onSystemAudioStop` on headphone unplug (`.oldDeviceUnavailable`) or
///   permanent audio takeover so the caller sends `POST /api/screen {"audio":"none"}`.
///   On `stop()`, `AVAudioSession` is deactivated cleanly rather than playing
///   silent audio while paused (iOS background execution compliance); if iOS
///   suspends Dish while paused in background, `ScreenSessionManager` reconnects
///   the PC session automatically when the user taps Play.
package final class ScreenAudioPlayer: Sendable {

    private enum ProducerState {
        static let open = 0
        static let writing = 1
        static let closed = 2
    }

    package let ring = AudioRingBuffer()
    private let outputState = Mutex(OutputState())
    private let producerState = Atomic<Int>(ProducerState.closed)
    private let running = AtomicBool(false)
    private let onSystemAudioStop: @Sendable () -> Void

    private struct OutputState {
        var audioUnit: AudioComponentInstance?
        var observers: [NSObjectProtocol] = []
        var audioSessionActive = false
        var unitStarted = false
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
    /// active `mediaReceive` write.
    @discardableResult
    package func writeInterleavedFloat32(_ source: UnsafePointer<Float>, frameCount: Int) -> Int {
        let (exchanged, _) = producerState.compareExchange(
            expected: ProducerState.open,
            desired: ProducerState.writing,
            ordering: .acquiring
        )
        guard exchanged else { return 0 }
        let written = ring.writeInterleavedFloat32(source, frameCount: frameCount)
        producerState.store(ProducerState.open, ordering: .releasing)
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
        outputState.withLock { state in
            running.set(false)
            closeProducer()
            stopOutputLocked(&state)
            ring.reset()
        }
    }

    /// Test seam exercising the exact `screenAudioRenderCallback` function
    /// (including buffer bounds checks and `ThreadRole.audioRender` lock checks).
    package static func invokeRenderCallbackForTesting(
        ring: AudioRingBuffer,
        frameCount: UInt32,
        bufferList: UnsafeMutablePointer<AudioBufferList>?
    ) -> OSStatus {
        var flags = AudioUnitRenderActionFlags()
        var timestamp = AudioTimeStamp()
        return screenAudioRenderCallback(
            inRefCon: Unmanaged.passUnretained(ring).toOpaque(),
            ioActionFlags: &flags,
            inTimeStamp: &timestamp,
            inBusNumber: 0,
            inNumberFrames: frameCount,
            ioData: bufferList
        )
    }

    // MARK: - Producer Gate & RemoteIO / AVAudioSession

    private func closeProducer() {
        while true {
            let (exchanged, current) = producerState.compareExchange(
                expected: ProducerState.open,
                desired: ProducerState.closed,
                ordering: .acquiringAndReleasing
            )
            if exchanged || current == ProducerState.closed {
                return
            }
            sched_yield()
        }
    }

    private func stopOutputLocked(_ state: inout OutputState) {
        if let unit = state.audioUnit {
            if state.unitStarted {
                AudioOutputUnitStop(unit)
            }
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            state.audioUnit = nil
        }
        state.unitStarted = false
        if state.audioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            state.audioSessionActive = false
        }
        for token in state.observers {
            NotificationCenter.default.removeObserver(token)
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
        state.audioUnit = unit
        state.unitStarted = true
        state.audioSessionActive = true
        state.observers = installSessionObservers()
        return true
    }

    private func buildRemoteIOUnit() -> AudioComponentInstance? {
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
            inputProcRefCon: Unmanaged.passUnretained(ring).toOpaque()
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

    private func installSessionObservers() -> [NSObjectProtocol] {
        let center = NotificationCenter.default
        let interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            self?.handleInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
        }
        let routeChange = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            self?.handleRouteChange(reasonRaw: reasonRaw)
        }
        return [interruption, routeChange]
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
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

    private func handleRouteChange(reasonRaw: UInt?) {
        guard let reasonRaw, let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
        // Headphones unplugged or Bluetooth output dropped: stop PC sound on
        // this device (`{"audio":"none"}`, never switching sound back to the TV).
        if reason == .oldDeviceUnavailable, running.get() {
            stop()
            onSystemAudioStop()
        }
    }

    private func pauseUnit() {
        outputState.withLock { state in
            guard let unit = state.audioUnit, state.unitStarted else { return }
            AudioOutputUnitStop(unit)
            state.unitStarted = false
        }
    }

    private func resumeUnit() {
        outputState.withLock { state in
            guard let unit = state.audioUnit, !state.unitStarted else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            if AudioOutputUnitStart(unit) == noErr {
                state.unitStarted = true
            }
        }
    }
}
