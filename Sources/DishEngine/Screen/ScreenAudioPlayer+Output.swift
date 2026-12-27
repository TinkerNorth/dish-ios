// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import AVFoundation
import Foundation

/// RemoteIO `AudioUnit`, `AVAudioSession`, and interruption/route-change
/// lifecycle helpers for `ScreenAudioPlayer`. Every hardware/XPC call executes
/// strictly OUTSIDE `outputState`'s lock on `screenAudioControlQueue`.
extension ScreenAudioPlayer {

    struct DetachSnapshot {
        let audioUnitAddress: Int
        let unitStarted: Bool
        let audioSessionActive: Bool
        let observers: [ObserverBox]
    }

    /// Detaches handles under a brief lock hold, then stops RemoteIO, deactivates
    /// `AVAudioSession`, and removes observers strictly OUTSIDE any lock.
    func teardownOutputUnlocked() {
        let detached = outputState.withLock { state -> DetachSnapshot in
            let snap = DetachSnapshot(
                audioUnitAddress: state.audioUnitAddress,
                unitStarted: state.unitStarted,
                audioSessionActive: state.audioSessionActive,
                observers: state.observers
            )
            state.audioUnitAddress = 0
            state.unitStarted = false
            state.audioSessionActive = false
            state.observers = []
            return snap
        }
        if let raw = UnsafeMutableRawPointer(bitPattern: detached.audioUnitAddress) {
            let unit = AudioComponentInstance(raw)
            if detached.unitStarted {
                AudioOutputUnitStop(unit)
            }
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        if detached.audioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        for box in detached.observers {
            box.removeAndRelease()
        }
    }

    /// Configures `AVAudioSession` and RemoteIO strictly OUTSIDE any lock, then
    /// installs the live handles in a brief lock hold.
    func startAudioOutputUnlocked(expectedEpoch: Int) -> Bool {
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
        let observers = installSessionObservers()
        guard controlEpoch.load(ordering: .acquiring) == expectedEpoch else {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            for box in observers {
                box.removeAndRelease()
            }
            return false
        }
        outputState.withLock { state in
            state.audioUnitAddress = Int(bitPattern: unit)
            state.unitStarted = true
            state.audioSessionActive = true
            state.observers = observers
        }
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

    func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            pauseUnitUnlocked()
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
            if options.contains(.shouldResume), running.get() {
                resumeUnitUnlocked()
            } else if running.get() {
                running.set(false)
                controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
                performStopOnControlThread()
                onSystemAudioStop()
            }
        @unknown default:
            break
        }
    }

    func handleRouteChange(reasonRaw: UInt?) {
        guard let reasonRaw, let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
        if reason == .oldDeviceUnavailable, running.get() {
            running.set(false)
            controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
            performStopOnControlThread()
            onSystemAudioStop()
        }
    }

    private func pauseUnitUnlocked() {
        let addr = outputState.withLock { state -> Int in
            guard state.unitStarted else { return 0 }
            state.unitStarted = false
            return state.audioUnitAddress
        }
        if let raw = UnsafeMutableRawPointer(bitPattern: addr) {
            AudioOutputUnitStop(AudioComponentInstance(raw))
        }
    }

    private func resumeUnitUnlocked() {
        let addr = outputState.withLock { state -> Int in
            guard !state.unitStarted else { return 0 }
            return state.audioUnitAddress
        }
        guard let raw = UnsafeMutableRawPointer(bitPattern: addr) else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if AudioOutputUnitStart(AudioComponentInstance(raw)) == noErr {
            outputState.withLock { state in
                if state.audioUnitAddress == addr {
                    state.unitStarted = true
                }
            }
        }
    }
}
