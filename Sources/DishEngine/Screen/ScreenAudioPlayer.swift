// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import AVFoundation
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
    guard let ioData else { return noErr }
    let ring = Unmanaged<AudioRingBuffer>.fromOpaque(inRefCon).takeUnretainedValue()
    let buffer = ioData.pointee.mBuffers
    guard let rawPtr = buffer.mData else { return noErr }
    let floatPtr = rawPtr.assumingMemoryBound(to: Float.self)
    ring.readInterleavedFloat32(into: floatPtr, frameCount: Int(inNumberFrames))
    return noErr
}

/// Protocol 6 low-latency 5 ms Opus audio player built on pure Apple
/// `AudioToolbox` (`AudioConverter` + RemoteIO `AudioUnit`) and `AVAudioSession`.
///
/// - Decode path (`ingestPacket`): runs on `mediaReceive`, decodes 5 ms Opus
///   frames (recovering single-packet gaps via `REDUNDANT` `previous` packet)
///   and pushes PCM into lock-free `AudioRingBuffer`.
/// - Render path (`screenAudioRenderCallback`): runs on CoreAudio's real-time
///   render thread, pulling from `AudioRingBuffer` with zero locks.
/// - Session path (`AVAudioSession`): configures `.playback` with 5 ms I/O
///   buffer, pauses/resumes on transient interruptions, and notifies
///   `onSystemAudioStop` on headphone unplug (`.oldDeviceUnavailable`) or
///   permanent audio takeover so the caller sends `POST /api/screen {"audio":"none"}`.
package final class ScreenAudioPlayer: Sendable {

    package let ring = AudioRingBuffer()
    /// Decoder and sequence state live behind a single-thread-owned box; accessed
    /// only on the media receive thread (never on the real-time audio render thread).
    private let decodeState = Mutex(DecodeState())
    private let outputState = Mutex(OutputState())
    private let running = AtomicBool(false)
    private let onSystemAudioStop: @Sendable () -> Void

    private struct DecodeState {
        var decoder: Opus5msDecoder?
        var hasLastSeq = false
        var lastSeq: UInt32 = 0
        var packetsDecoded: UInt64 = 0
        var redundantRecoveries: UInt64 = 0
        var decoderFailed = false
    }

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

    /// Starts the Opus decoder and (when `enableHardwareOutput` is true)
    /// configures `AVAudioSession` `.playback` + RemoteIO `AudioUnit`.
    /// Returns `false` if the Opus decoder or audio output could not start.
    @discardableResult
    package func start(enableHardwareOutput: Bool = true) -> Bool {
        let decoderReady = decodeState.withLock { state -> Bool in
            if state.decoder == nil {
                state.decoder = Opus5msDecoder()
            }
            state.hasLastSeq = false
            state.lastSeq = 0
            state.decoderFailed = (state.decoder == nil)
            return state.decoder != nil
        }
        guard decoderReady else { return false }
        ring.reset()
        running.set(true)
        guard enableHardwareOutput else { return true }
        return startAudioOutput()
    }

    /// Stops RemoteIO playback, clears the ring buffer, and removes session observers.
    package func stop() {
        running.set(false)
        outputState.withLock { state in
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
        ring.reset()
    }

    /// Decodes one received protocol 6 `AUDIO` packet on the media receive thread.
    /// Recovers single-packet drops via the `REDUNDANT` `previous` packet before
    /// decoding `primary`, and ignores silence gaps (no `seq` jump -> no loss).
    package func ingestPacket(_ packet: MediaAudioPacket) {
        guard running.get() else { return }
        decodeState.withLock { state in
            guard let decoder = state.decoder else { return }
            if state.hasLastSeq {
                let delta = packet.seq &- state.lastSeq
                // Duplicate or reordered older packet.
                if delta == 0 || delta >= 0x8000_0000 {
                    return
                }
                if delta == 2, let previous = packet.previous {
                    if decoder.decode(previous, into: ring) != nil {
                        state.packetsDecoded += 1
                        state.redundantRecoveries += 1
                    }
                } else if delta > 2 {
                    decoder.reset()
                }
            }
            state.hasLastSeq = true
            state.lastSeq = packet.seq
            if decoder.decode(packet.primary, into: ring) != nil {
                state.packetsDecoded += 1
            }
        }
    }

    /// Snapshot of decode/recovery counts for tests and diagnostics.
    package var decodeCounts: (decoded: UInt64, recovered: UInt64) {
        decodeState.withLock { ($0.packetsDecoded, $0.redundantRecoveries) }
    }

    // MARK: - RemoteIO & AVAudioSession

    private func startAudioOutput() -> Bool {
        outputState.withLock { state in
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
            } else {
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
