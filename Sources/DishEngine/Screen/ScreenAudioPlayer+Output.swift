// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AudioToolbox
import AVFoundation
import Foundation

/// Pure route-change outcome distinguishing D-91 personal headphone unplug privacy
/// (iOS/iPadOS only) from HDMI/AirPlay/USB-C/tvOS output route recovery.
package enum AudioRouteLossDecision: Equatable, Sendable {
    case stopForPersonalHeadphonePrivacy
    case recoverOutput
    case ignore
}

/// RemoteIO `AudioUnit`, `AVAudioSession`, and interruption/route-change
/// lifecycle helpers for `ScreenAudioPlayer`. Every hardware/XPC call executes
/// strictly OUTSIDE `outputState`'s lock on `screenAudioControlQueue`.
extension ScreenAudioPlayer {

    private static let personalOutputPortTypes: Set = [
        "Headphones",
        "BluetoothA2DPOutput",
        "BluetoothHFP",
        "BluetoothLE",
        "USBAudio",
        "HeadsetMic"
    ]
    private static let builtInSpeakerPortTypes: Set = [
        "Speaker",
        "Receiver"
    ]

    struct DetachSnapshot {
        let audioUnitAddress: Int
        let unitStarted: Bool
        let audioSessionActive: Bool
        let observers: [ObserverBox]
    }

    /// Pure classifier deciding whether an `AVAudioSession.routeChangeNotification`
    /// triggers D-91 personal headphone privacy stop, automatic RemoteIO rebuild,
    /// or no action.
    package static func classifyRouteChange(
        isTvOS: Bool,
        reasonRaw: UInt,
        previousOutputPortTypes: [String],
        currentOutputPortTypes: [String]
    ) -> AudioRouteLossDecision {
        guard let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return .ignore }
        switch reason {
        case .oldDeviceUnavailable:
            if !isTvOS {
                let leftPersonal = previousOutputPortTypes.contains { personalOutputPortTypes.contains($0) }
                let landedOnBuiltIn = currentOutputPortTypes.contains { builtInSpeakerPortTypes.contains($0) }
                if leftPersonal, landedOnBuiltIn {
                    return .stopForPersonalHeadphonePrivacy
                }
            }
            return .recoverOutput
        case .newDeviceAvailable, .categoryChange, .override, .routeConfigurationChange, .wakeFromSleep:
            return .recoverOutput
        default:
            return .ignore
        }
    }

    /// Detaches handles under a brief lock hold, then stops RemoteIO, deactivates
    /// `AVAudioSession`, and removes observers strictly OUTSIDE any lock.
    func teardownOutputUnlocked(disposeNativeUnit: Bool = true) {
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
        unitPlaying.store(false, ordering: .releasing)
        if disposeNativeUnit, let raw = UnsafeMutableRawPointer(bitPattern: detached.audioUnitAddress) {
            let unit = AudioComponentInstance(raw)
            if detached.unitStarted {
                AudioOutputUnitStop(unit)
            }
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        if disposeNativeUnit, detached.audioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        for box in detached.observers {
            box.removeAndRelease()
        }
    }

    /// Configures `AVAudioSession` and RemoteIO strictly OUTSIDE any lock, then
    /// installs the live handles in a brief lock hold. Uses `.measurement` mode
    /// on iOS (bypassing system DSP) and `.default` on tvOS HDMI/eARC, negotiating
    /// stereo, 5.1 (`MPEG_5_1_A`), or 7.1 (`MPEG_7_1_C`) output channels.
    func startAudioOutputUnlocked(requestedChannels: Int, expectedEpoch: Int) -> Bool {
        let session = AVAudioSession.sharedInstance()
        guard let negotiatedChannels = configureAudioSession(session, requestedChannels: requestedChannels) else {
            return false
        }
        outputChannelsWord.store(negotiatedChannels, ordering: .releasing)
        ring.reconfigure(channels: negotiatedChannels)
        var unit = buildRemoteIOUnit(channels: negotiatedChannels)
        if unit == nil, negotiatedChannels > 2 {
            outputChannelsWord.store(AudioRingBuffer.channels, ordering: .releasing)
            ring.reconfigure(channels: AudioRingBuffer.channels)
            unit = buildRemoteIOUnit(channels: AudioRingBuffer.channels)
        }
        guard let unit else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return false
        }
        guard AudioOutputUnitStart(unit) == noErr else {
            disposeUnitAndDeactivate(unit, session: session, stopFirst: false)
            return false
        }
        let observers = installSessionObservers()
        guard controlEpoch.load(ordering: .acquiring) == expectedEpoch else {
            disposeUnitAndDeactivate(unit, session: session, stopFirst: true)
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
        unitPlaying.store(true, ordering: .releasing)
        return true
    }

    private func configureAudioSession(_ session: AVAudioSession, requestedChannels: Int) -> Int? {
        do {
            #if os(tvOS)
            try session.setCategory(.playback, mode: .default, options: [])
            #else
            try session.setCategory(.playback, mode: .measurement, options: [])
            #endif
            try session.setPreferredSampleRate(Opus5msDecoder.sampleRate)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            let burstFrames = max(Int((session.ioBufferDuration * Opus5msDecoder.sampleRate).rounded()), 64)
            hardwareBurstFramesWord.store(burstFrames, ordering: .relaxed)
            let hwMax = max(session.maximumOutputNumberOfChannels, 2)
            let portName = session.currentRoute.outputs.first?.portName ?? ""
            outputDeviceBox.store(OutputDeviceInfoBox(portName: portName, maxChannels: hwMax))
            let desiredChannels = min(requestedChannels, hwMax)
            // Always set preferred output channels — including `2` on stereo downgrade (`APP-EDGE-10`).
            try? session.setPreferredOutputNumberOfChannels(desiredChannels)
            let actual = session.outputNumberOfChannels
            if requestedChannels >= 8, actual >= 8 {
                return 8
            }
            if requestedChannels >= 6, actual >= 6 {
                return 6
            }
            return AudioRingBuffer.channels
        } catch {
            return nil
        }
    }

    private func disposeUnitAndDeactivate(_ unit: AudioComponentInstance, session: AVAudioSession, stopFirst: Bool) {
        if stopFirst {
            AudioOutputUnitStop(unit)
        }
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func buildRemoteIOUnit(channels: Int) -> AudioComponentInstance? {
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

        var streamFormat = Self.float32Format(channels: channels)
        let formatStatus = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            0,
            &streamFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        applySurroundChannelLayout(unit: unit, channels: channels)
        var callback = AURenderCallbackStruct(inputProc: screenAudioRenderCallback, inputProcRefCon: storagePtr)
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

    private func applySurroundChannelLayout(unit: AudioComponentInstance, channels: Int) {
        guard let layoutTag = Self.channelLayoutTag(for: channels) else { return }
        var layout = AudioChannelLayout(
            mChannelLayoutTag: layoutTag,
            mChannelBitmap: AudioChannelBitmap(rawValue: 0),
            mNumberChannelDescriptions: 0,
            mChannelDescriptions: AudioChannelDescription()
        )
        _ = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_AudioChannelLayout,
            kAudioUnitScope_Input,
            0,
            &layout,
            UInt32(MemoryLayout<AudioChannelLayout>.size)
        )
    }

    package static func channelLayoutTag(for channels: Int) -> AudioChannelLayoutTag? {
        switch channels {
        case 6: kAudioChannelLayoutTag_MPEG_5_1_A
        case 8: kAudioChannelLayoutTag_MPEG_7_1_C
        default: nil
        }
    }

    private static func float32Format(channels: Int) -> AudioStreamBasicDescription {
        let bytesPerFrame = UInt32(channels * MemoryLayout<Float>.size)
        return AudioStreamBasicDescription(
            mSampleRate: Opus5msDecoder.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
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
        let routeChange = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] note in
            guard let player = self else { return }
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let prevRoute = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            let prevPorts = prevRoute?.outputs.map(\.portType.rawValue) ?? []
            screenAudioControlQueue.async {
                let currPorts = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue)
                player.handleRouteChange(reasonRaw: reasonRaw, previousOutputPortTypes: prevPorts, currentOutputPortTypes: currPorts)
            }
        }
        let mediaReset = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let player = self else { return }
            screenAudioControlQueue.async {
                player.handleMediaServicesReset()
            }
        }
        return [ObserverBox(interruption), ObserverBox(routeChange), ObserverBox(mediaReset)]
    }

    func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            // ERR-WIRE-15 exact order: drain producer -> pause AudioUnit -> reset ring.
            closeProducer()
            pauseUnitUnlocked()
            ring.reset()
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
            let shouldAutoResume = options.contains(.shouldResume) || isForegroundStream.load(ordering: .acquiring)
            if shouldAutoResume, running.load(ordering: .acquiring) {
                resumeUnitUnlocked()
                if running.load(ordering: .acquiring) {
                    producerState.store(ProducerState.open, ordering: .releasing)
                }
            } else if running.load(ordering: .acquiring) {
                running.store(false, ordering: .releasing)
                controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
                performStopOnControlThread()
                onSystemAudioStop()
            }
        @unknown default:
            break
        }
    }

    func handleRouteChange(
        reasonRaw: UInt?,
        previousOutputPortTypes: [String] = [],
        currentOutputPortTypes: [String] = []
    ) {
        guard let reasonRaw, running.load(ordering: .acquiring) else { return }
        #if os(tvOS)
        let isTvOS = true
        #else
        let isTvOS = false
        #endif
        let decision = Self.classifyRouteChange(
            isTvOS: isTvOS,
            reasonRaw: reasonRaw,
            previousOutputPortTypes: previousOutputPortTypes,
            currentOutputPortTypes: currentOutputPortTypes
        )
        switch decision {
        case .stopForPersonalHeadphonePrivacy:
            running.store(false, ordering: .releasing)
            controlEpoch.wrappingAdd(1, ordering: .acquiringAndReleasing)
            performStopOnControlThread()
            onSystemAudioStop()
        case .recoverOutput:
            let epoch = controlEpoch.load(ordering: .acquiring)
            recoverOutputUnlocked(retryStep: 0, expectedEpoch: epoch)
        case .ignore:
            break
        }
    }

    func handleMediaServicesReset() {
        closeProducer()
        teardownOutputUnlocked(disposeNativeUnit: false)
        ring.reset()
        guard running.load(ordering: .acquiring) else { return }
        let epoch = controlEpoch.load(ordering: .acquiring)
        recoverOutputUnlocked(retryStep: 0, expectedEpoch: epoch)
    }

    func recoverOutputUnlocked(retryStep: Int, expectedEpoch: Int) {
        guard running.load(ordering: .acquiring), controlEpoch.load(ordering: .acquiring) == expectedEpoch else { return }
        closeProducer()
        teardownOutputUnlocked()
        let requested = activeChannels
        if startAudioOutputUnlocked(requestedChannels: requested, expectedEpoch: expectedEpoch) {
            producerState.store(ProducerState.open, ordering: .releasing)
            return
        }
        guard running.load(ordering: .acquiring),
              controlEpoch.load(ordering: .acquiring) == expectedEpoch,
              retryStep < Self.retryBackoffMs.count else { return }
        let delayMs = Self.retryBackoffMs[retryStep]
        screenAudioControlQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
            self?.recoverOutputUnlocked(retryStep: retryStep + 1, expectedEpoch: expectedEpoch)
        }
    }

    private func pauseUnitUnlocked() {
        let addr = outputState.withLock { state -> Int in
            guard state.unitStarted else { return 0 }
            state.unitStarted = false
            return state.audioUnitAddress
        }
        unitPlaying.store(false, ordering: .releasing)
        if let raw = UnsafeMutableRawPointer(bitPattern: addr) {
            AudioOutputUnitStop(AudioComponentInstance(raw))
        }
    }

    private func resumeUnitUnlocked() {
        let addr = outputState.withLock { state -> Int in
            guard !state.unitStarted else { return 0 }
            return state.audioUnitAddress
        }
        if let raw = UnsafeMutableRawPointer(bitPattern: addr) {
            try? AVAudioSession.sharedInstance().setActive(true)
            if AudioOutputUnitStart(AudioComponentInstance(raw)) == noErr {
                outputState.withLock { state in
                    if state.audioUnitAddress == addr {
                        state.unitStarted = true
                    }
                }
                unitPlaying.store(true, ordering: .releasing)
                return
            }
        }
        if running.load(ordering: .acquiring) {
            let epoch = controlEpoch.load(ordering: .acquiring)
            recoverOutputUnlocked(retryStep: 0, expectedEpoch: epoch)
        }
    }
}
