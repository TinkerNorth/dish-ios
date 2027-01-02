// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator of the live stream's settings: the
/// `Ticker`-backed 350 ms Fast Path 1 debounce, live Satellite/Moonlight
/// reconfiguration dispatch, the D-110 video and audio reset and save of the
/// session's layer (`StreamSettingsLayers` holds the cascade), and D-102
/// actionable single-fix diagnostics.
@MainActor
package final class StreamSettingsCoordinator {
    package static let liveDebounceSeconds: TimeInterval = 0.35

    package let layers: StreamSettingsLayers
    let quickSettingsDebouncePending = StateSource<Bool>(initial: false)

    private let screen: ScreenSessionManager
    private let network: NetworkStack
    private let hardwareCaps: any HardwareCapabilitiesProviding
    private let audioOutput: any AudioOutputInfoProviding
    private let debounceTicker: any Ticker
    private var pendingDebouncedMutation: ((inout StreamQuickSettings) -> Void)? {
        didSet {
            quickSettingsDebouncePending.setState(pendingDebouncedMutation != nil)
        }
    }

    var onSessionModeChanged: (@MainActor (_ pcId: String, _ mode: SessionInputMode?) -> Void)?
    var onOverlayInteraction: (@MainActor () -> Void)?
    var onReconnectRequested: (@MainActor (_ pcId: String) -> Void)?

    package init(
        layers: StreamSettingsLayers,
        screen: ScreenSessionManager,
        network: NetworkStack,
        hardwareCaps: any HardwareCapabilitiesProviding,
        audioOutput: any AudioOutputInfoProviding,
        debounceTicker: any Ticker
    ) {
        self.layers = layers
        self.screen = screen
        self.network = network
        self.hardwareCaps = hardwareCaps
        self.audioOutput = audioOutput
        self.debounceTicker = debounceTicker
    }

    var displayMetrics: ScreenDisplayMetrics {
        screen.displayMetrics
    }

    var activePictureStreamPcId: String? {
        network.moonlight.activeVideoHostId ?? screen.activePicturePcId
    }

    var activePictureStreamAppId: String? {
        if network.moonlight.activeVideoHostId != nil {
            return network.moonlight.activeVideoAppId
        }
        guard let pcId = screen.activePicturePcId else { return nil }
        return screen.snapshot(for: pcId).state?.app?.id
    }

    func streamCapabilityGate(for pcId: String? = nil) -> StreamCapabilityGate {
        guard let pcId else {
            return StreamCapabilityGate.resolve(display: screen.displayMetrics, device: hardwareCaps)
        }
        if ConnectionHub.isMoonlight(pcId) {
            return StreamCapabilityGate.resolve(
                display: screen.displayMetrics,
                moonlightCodecSupport: network.moonlight.hostFacts[pcId]?.codecSupport,
                device: hardwareCaps
            )
        }
        return StreamCapabilityGate.resolve(
            display: screen.displayMetrics,
            hostScreen: network.wifi.get(pcId)?.hostScreenCapabilities,
            device: hardwareCaps
        )
    }

    func pcStreamSettingsFacts(for pcId: String) -> PcStreamSettingsFacts {
        PcStreamSettingsFacts(
            current: layers.settings(for: pcId),
            sparse: layers.sparse(for: pcId),
            inherited: layers.globalDefaults,
            display: displayMetrics,
            capabilityGate: streamCapabilityGate(for: pcId)
        )
    }

    func removeAllSettings(for pcId: String) {
        layers.removeStored(for: pcId)
        clearLiveSessionOverrides(for: pcId)
    }

    func migratePcId(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        layers.migratePcId(from: oldId, to: newId)
        clearLiveSessionOverrides(for: oldId)
    }

    func clearLiveSessionOverrides(for pcId: String) {
        let active = activePictureStreamPcId
        if active == nil || active == pcId {
            cancelDebouncedQuickSettings()
        }
        layers.setLive(.empty, for: pcId)
    }

    func perform(_ intent: LiveQuickSettingsIntent) {
        switch intent {
        case let .update(mutate): updateActivePictureQuickSettings(mutate)
        case let .updateDebounced(mutate): scheduleDebouncedQuickSettings(mutate)
        case .flushDebounced: flushDebouncedQuickSettings()
        case .cancelDebounced: cancelDebouncedQuickSettings()
        case .resetVideo: resetActiveVideoQuickSettings()
        case .resetAudio: resetActiveAudioQuickSettings()
        case .saveVideoForCurrentGame: saveActiveSettingsForCurrentGame(.video)
        case .saveVideoForCurrentPc: saveActiveSettingsForCurrentPc(.video)
        case .saveAudioForCurrentGame: saveActiveSettingsForCurrentGame(.audio)
        case .saveAudioForCurrentPc: saveActiveSettingsForCurrentPc(.audio)
        }
    }

    func scheduleDebouncedQuickSettings(_ mutate: @escaping (inout StreamQuickSettings) -> Void) {
        pendingDebouncedMutation = mutate
        debounceTicker.start(every: Self.liveDebounceSeconds) { [weak self] in
            self?.flushDebouncedQuickSettings()
        }
    }

    func flushDebouncedQuickSettings() {
        debounceTicker.stop()
        guard let pending = pendingDebouncedMutation else { return }
        pendingDebouncedMutation = nil
        updateActivePictureQuickSettings(pending)
    }

    func cancelDebouncedQuickSettings() {
        debounceTicker.stop()
        pendingDebouncedMutation = nil
    }

    func updateActivePictureQuickSettings(_ mutate: @escaping (inout StreamQuickSettings) -> Void) {
        guard let pcId = activePictureStreamPcId else { return }
        let appId = activePictureStreamAppId
        let base = layers.resolved(for: pcId, appId: appId, includeLive: false)
        let previous = layers.resolved(for: pcId, appId: appId)
        var next = previous
        mutate(&next)
        guard next != previous else { return }
        layers.setLive(SparseStreamSettings.diff(from: base, to: next), for: pcId)
        dispatchLiveStreamReconfigure(from: previous, to: next, pcId: pcId)
    }

    func dispatchLiveStreamReconfigure(
        from previous: StreamQuickSettings,
        to next: StreamQuickSettings,
        pcId: String
    ) {
        let isSatellite = !ConnectionHub.isMoonlight(pcId)
        let fastPath = StreamReconfigureFastPath.classify(from: previous, to: next, isSatellite: isSatellite)
        if previous.sessionMode != next.sessionMode {
            onSessionModeChanged?(pcId, next.sessionMode.sessionInputMode)
        }
        guard fastPath != .none else { return }
        if isSatellite {
            Task { [weak self] in
                _ = await self?.screen.applyLiveQuickSettings(next, fastPath: fastPath, on: pcId)
            }
        } else {
            network.moonlight.reconfigureLiveVideoStream(hostId: pcId)
        }
    }

    func resetActiveVideoQuickSettings() {
        cancelDebouncedQuickSettings()
        resetActive(.video)
    }

    func resetActiveAudioQuickSettings() {
        resetActive(.audio)
    }

    private func resetActive(_ domain: StreamSettingsDomain) {
        guard let pcId = activePictureStreamPcId else { return }
        let appId = activePictureStreamAppId
        let previous = layers.resolved(for: pcId, appId: appId)
        layers.resetLive(domain, for: pcId)
        dispatchLiveStreamReconfigure(from: previous, to: layers.resolved(for: pcId, appId: appId), pcId: pcId)
    }

    func saveActiveSettingsForCurrentGame(_ domain: StreamSettingsDomain) {
        guard let pcId = activePictureStreamPcId, let appId = activePictureStreamAppId else { return }
        layers.saveLive(domain, toGame: appId, on: pcId)
    }

    func saveActiveSettingsForCurrentPc(_ domain: StreamSettingsDomain) {
        guard let pcId = activePictureStreamPcId else { return }
        layers.saveLive(domain, toPc: pcId, playing: activePictureStreamAppId)
    }

    func setAudioStreamSource(_ source: ScreenAudioSourceV8, for pcId: String) {
        onOverlayInteraction?()
        guard !ConnectionHub.isMoonlight(pcId),
              network.wifi.speaksProtocol8(for: pcId),
              screen.activeV8StreamId(for: pcId) != nil else { return }
        Task { [weak self] in
            _ = await self?.screen.patchV8AudioSource(source, on: pcId)
        }
    }

    func resolveMoonlightLaunchParameters(
        hostId: String,
        appId: String
    ) -> (config: MoonlightStreamConfig, virtualDisplay: Bool, doubleRefresh: Bool) {
        let resolved = layers.resolved(for: hostId, appId: appId)
        let display = screen.displayMetrics
        let hostInfo = network.moonlight.hostFacts[hostId]
        let codecSupport = hostInfo?.codecSupport ?? [.h264, .hevc]
        let config = resolved.resolveMoonlightConfig(
            displayWidth: display.widthPx,
            displayHeight: display.heightPx,
            displayMaxFps: display.maxFps,
            displaySupportsHdr10: display.supportsHdr10Display,
            deviceSupportsAv1: hardwareCaps.supportsHardwareAv1(),
            deviceMaxAudioChannels: audioOutput.maxOutputChannels(),
            hostCodecSupport: codecSupport
        )
        return (config: config, virtualDisplay: resolved.displayStrategy == .virtual, doubleRefresh: resolved.doubleRefresh)
    }

    func activeStreamDiagnosticFix(for fact: PcScreenFact) -> StreamDiagnosticFix? {
        classifyActiveStreamDiagnosticFix(for: fact, screen: screen)
    }

    func applyStreamDiagnosticFix(_ fix: StreamDiagnosticFix, for pcId: String) {
        switch fix {
        case .udpPortBlocked:
            onReconnectRequested?(pcId)
        case .headlessDisplayOff:
            updateActivePictureQuickSettings { $0.displayStrategy = .virtual }
        case .sustainedPacketLoss:
            updateActivePictureQuickSettings {
                $0.bitrate = $0.bitrate.steppedDown
                $0.bitrateMbps = $0.bitrate.mbps
            }
        case .decoderFallbackToH264:
            updateActivePictureQuickSettings { $0.codec = .h264 }
        }
    }

    func applyActivePictureDiagnosticFix(_ fix: StreamDiagnosticFix) {
        guard let pcId = activePictureStreamPcId else { return }
        applyStreamDiagnosticFix(fix, for: pcId)
    }
}
