// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator owning the 3-tier stream settings cascade
/// (`Global -> Per-PC -> Per-Game -> Live Session`), strict D-110 Video vs Audio
/// live-session isolation, `Ticker`-backed 350 ms Fast Path 1 live debounce (replacing
/// `TVDebounceController`), live Satellite/Moonlight reconfiguration dispatch, and
/// D-102 actionable single-fix diagnostics.
@MainActor
package final class StreamSettingsCoordinator {
    package static let liveDebounceSeconds: TimeInterval = 0.35

    package let globalStreamSettings: GlobalStreamSettingsStore
    package let quickSettings: StreamQuickSettingsStore
    package let perGameStreamSettings: PerGameStreamSettingsStore
    let liveSessionStreamOverrides = StateSource<[String: SparseStreamSettings]>(initial: [:])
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
        globalStreamSettings: GlobalStreamSettingsStore,
        quickSettings: StreamQuickSettingsStore,
        perGameStreamSettings: PerGameStreamSettingsStore,
        screen: ScreenSessionManager,
        network: NetworkStack,
        hardwareCaps: any HardwareCapabilitiesProviding = SystemHardwareCapabilitiesProvider(),
        audioOutput: any AudioOutputInfoProviding = SystemAudioOutputInfoProvider(),
        debounceTicker: any Ticker = TimerTicker()
    ) {
        self.globalStreamSettings = globalStreamSettings
        self.quickSettings = quickSettings
        self.perGameStreamSettings = perGameStreamSettings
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

    var globalStreamDefaults: StreamQuickSettings {
        globalStreamSettings.settings
    }

    func streamCapabilityGate(for pcId: String? = nil) -> StreamCapabilityGate {
        guard let pcId else {
            return StreamCapabilityGate.resolve(display: screen.displayMetrics)
        }
        if ConnectionHub.isMoonlight(pcId) {
            return StreamCapabilityGate.resolve(
                display: screen.displayMetrics,
                moonlightCodecSupport: network.moonlight.hostFacts[pcId]?.codecSupport
            )
        }
        return StreamCapabilityGate.resolve(
            display: screen.displayMetrics,
            hostScreen: network.wifi.get(pcId)?.hostScreenCapabilities
        )
    }

    func pcStreamSettingsFacts(for pcId: String) -> PcStreamSettingsFacts {
        PcStreamSettingsFacts(
            current: quickSettings(for: pcId),
            sparse: perPcSparseSettings(for: pcId),
            inherited: globalStreamDefaults,
            display: displayMetrics,
            capabilityGate: streamCapabilityGate(for: pcId)
        )
    }

    func updateGlobalStreamSettings(_ mutate: (inout StreamQuickSettings) -> Void) {
        globalStreamSettings.update(mutate)
    }

    func resetGlobalStreamSettings() {
        globalStreamSettings.reset()
    }

    func quickSettings(for pcId: String) -> StreamQuickSettings {
        quickSettings.settings(for: pcId, inheriting: globalStreamSettings.settings)
    }

    func updateQuickSettings(for pcId: String, _ mutate: (inout StreamQuickSettings) -> Void) {
        quickSettings.update(for: pcId, inheriting: globalStreamSettings.settings, mutate)
    }

    func resetQuickSettings(for pcId: String) {
        quickSettings.reset(for: pcId)
    }

    func perPcSparseSettings(for pcId: String) -> SparseStreamSettings {
        quickSettings.sparseSettings(for: pcId)
    }

    func updatePerPcSparseSettings(for pcId: String, _ mutate: (inout SparseStreamSettings) -> Void) {
        quickSettings.updateSparse(for: pcId, mutate)
    }

    func resetPerPcKnob(_ knob: StreamSettingKnob, for pcId: String) {
        quickSettings.resetKnob(knob, for: pcId)
    }

    func perGameSparseSettings(for pcId: String, appId: String) -> SparseStreamSettings {
        perGameStreamSettings.sparseSettings(for: pcId, appId: appId)
    }

    func hasPerGameOverrides(for pcId: String, appId: String) -> Bool {
        perGameStreamSettings.hasCustomOverrides(for: pcId, appId: appId)
    }

    func customSettingsAppIds(for pcId: String) -> Set<String> {
        perGameStreamSettings.customAppIds(for: pcId)
    }

    func updatePerGameSparseSettings(for pcId: String, appId: String, _ mutate: (inout SparseStreamSettings) -> Void) {
        perGameStreamSettings.updateSparse(for: pcId, appId: appId, mutate)
    }

    func resetPerGameKnob(_ knob: StreamSettingKnob, for pcId: String, appId: String) {
        perGameStreamSettings.resetKnob(knob, for: pcId, appId: appId)
    }

    func resetPerGameSettings(for pcId: String, appId: String) {
        perGameStreamSettings.reset(for: pcId, appId: appId)
    }

    func removeAllSettings(for pcId: String) {
        quickSettings.remove(for: pcId)
        perGameStreamSettings.removeAll(forPcId: pcId)
        clearLiveSessionOverrides(for: pcId)
    }

    func inheritedStreamSettings(for pcId: String, appId: String?) -> StreamQuickSettings {
        let perPc = quickSettings.sparseSettings(for: pcId)
        if appId != nil {
            return StreamSettingsCascade.resolve(global: globalStreamSettings.settings, perPc: perPc)
        }
        return globalStreamSettings.settings
    }

    func resolvedStreamSettings(
        for pcId: String,
        appId: String? = nil,
        includeLiveSession: Bool = true
    ) -> StreamQuickSettings {
        let perPc = quickSettings.sparseSettings(for: pcId)
        let perGame = appId.map { perGameStreamSettings.sparseSettings(for: pcId, appId: $0) } ?? .empty
        let live = includeLiveSession ? (liveSessionStreamOverrides.state[pcId] ?? .empty) : .empty
        return StreamSettingsCascade.resolve(
            global: globalStreamSettings.settings,
            perPc: perPc,
            perGame: perGame,
            liveSession: live
        )
    }

    func hasActiveLiveSessionOverrides(for pcId: String) -> Bool {
        !(liveSessionStreamOverrides.state[pcId]?.isEmpty ?? true)
    }

    func hasActiveLiveVideoOverrides(for pcId: String) -> Bool {
        liveSessionStreamOverrides.state[pcId]?.hasVideoOverrides ?? false
    }

    func hasActiveLiveAudioOverrides(for pcId: String) -> Bool {
        liveSessionStreamOverrides.state[pcId]?.hasAudioOverrides ?? false
    }

    func clearLiveSessionOverrides(for pcId: String) {
        cancelDebouncedQuickSettings()
        guard liveSessionStreamOverrides.state[pcId] != nil else { return }
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            copy.removeValue(forKey: pcId)
            return copy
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
        let base = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false)
        let previous = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        var next = previous
        mutate(&next)
        guard next != previous else { return }

        let nextLive = SparseStreamSettings.diff(from: base, to: next)
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            if nextLive.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = nextLive
            }
            return copy
        }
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
}

extension StreamSettingsCoordinator {
    func resetActivePictureQuickSettings() {
        cancelDebouncedQuickSettings()
        guard let pcId = activePictureStreamPcId else { return }
        let appId = activePictureStreamAppId
        let previous = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        clearLiveSessionOverrides(for: pcId)
        let next = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false)
        dispatchLiveStreamReconfigure(from: previous, to: next, pcId: pcId)
    }

    func resetActiveVideoQuickSettings() {
        cancelDebouncedQuickSettings()
        resetActiveDomainOverrides(clearing: { $0.clearingVideo() })
    }

    func resetActiveAudioQuickSettings() {
        resetActiveDomainOverrides(clearing: { $0.clearingAudio() })
    }

    private func resetActiveDomainOverrides(clearing: (SparseStreamSettings) -> SparseStreamSettings) {
        guard let pcId = activePictureStreamPcId else { return }
        let appId = activePictureStreamAppId
        let previous = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            let remaining = clearing(copy[pcId] ?? .empty)
            if remaining.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = remaining
            }
            return copy
        }
        let next = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        dispatchLiveStreamReconfigure(from: previous, to: next, pcId: pcId)
    }

    func saveActiveSessionSettingsForCurrentGame() {
        guard let pcId = activePictureStreamPcId,
              let appId = activePictureStreamAppId,
              !appId.isEmpty,
              let live = liveSessionStreamOverrides.state[pcId],
              !live.isEmpty else { return }
        let inherited = inheritedStreamSettings(for: pcId, appId: appId)
        let target = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        let sparse = SparseStreamSettings.diff(from: inherited, to: target)
        perGameStreamSettings.updateSparse(for: pcId, appId: appId) { $0 = sparse }
        clearLiveSessionOverrides(for: pcId)
    }

    func saveActiveSessionSettingsForCurrentPc() {
        guard let pcId = activePictureStreamPcId,
              let live = liveSessionStreamOverrides.state[pcId],
              !live.isEmpty else { return }
        promoteOverridesToPc(live, pcId: pcId, clearGameKnobs: { gameSparse in
            for knob in StreamSettingKnob.allCases where live.isCustomized(knob) {
                gameSparse.resetKnob(knob)
            }
            if live.doubleRefresh != nil {
                gameSparse.doubleRefresh = nil
            }
            if live.preferredProtocol != nil {
                gameSparse.preferredProtocol = nil
            }
        })
        clearLiveSessionOverrides(for: pcId)
    }

    func saveActiveVideoSettingsForCurrentGame() {
        saveDomainOverridesForGame(
            hasOverrides: { $0.hasVideoOverrides },
            extract: { $0.videoOnly() },
            clear: { $0.clearingVideo() }
        )
    }

    func saveActiveVideoSettingsForCurrentPc() {
        guard let pcId = activePictureStreamPcId,
              let live = liveSessionStreamOverrides.state[pcId],
              live.hasVideoOverrides else { return }
        let videoLive = live.videoOnly()
        promoteOverridesToPc(videoLive, pcId: pcId, clearGameKnobs: { gameSparse in
            for knob in StreamSettingKnob.allCases where !knob.isAudioKnob && videoLive.isCustomized(knob) {
                gameSparse.resetKnob(knob)
            }
            if videoLive.doubleRefresh != nil {
                gameSparse.doubleRefresh = nil
            }
        })
        replaceLiveOverrides(for: pcId, remaining: live.clearingVideo())
    }

    func saveActiveAudioSettingsForCurrentGame() {
        saveDomainOverridesForGame(
            hasOverrides: { $0.hasAudioOverrides },
            extract: { $0.audioOnly() },
            clear: { $0.clearingAudio() }
        )
    }

    private func saveDomainOverridesForGame(
        hasOverrides: (SparseStreamSettings) -> Bool,
        extract: (SparseStreamSettings) -> SparseStreamSettings,
        clear: (SparseStreamSettings) -> SparseStreamSettings
    ) {
        guard let pcId = activePictureStreamPcId,
              let appId = activePictureStreamAppId,
              !appId.isEmpty,
              let live = liveSessionStreamOverrides.state[pcId],
              hasOverrides(live) else { return }
        let inherited = inheritedStreamSettings(for: pcId, appId: appId)
        let target = extract(live).applying(onto: resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false))
        let diff = extract(SparseStreamSettings.diff(from: inherited, to: target))
        perGameStreamSettings.updateSparse(for: pcId, appId: appId) { existing in
            existing = clear(existing).merging(diff)
        }
        replaceLiveOverrides(for: pcId, remaining: clear(live))
    }

    func saveActiveAudioSettingsForCurrentPc() {
        guard let pcId = activePictureStreamPcId,
              let live = liveSessionStreamOverrides.state[pcId],
              live.hasAudioOverrides else { return }
        let audioLive = live.audioOnly()
        promoteOverridesToPc(audioLive, pcId: pcId, clearGameKnobs: { gameSparse in
            if audioLive.audio != nil {
                gameSparse.audio = nil
            }
            if audioLive.soundStrategy != nil {
                gameSparse.soundStrategy = nil
            }
        })
        replaceLiveOverrides(for: pcId, remaining: live.clearingAudio())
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
        let resolved = resolvedStreamSettings(for: hostId, appId: appId)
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

    private func promoteOverridesToPc(
        _ overrides: SparseStreamSettings,
        pcId: String,
        clearGameKnobs: (inout SparseStreamSettings) -> Void
    ) {
        let global = globalStreamSettings.settings
        let currentPerPc = StreamSettingsCascade.resolve(global: global, perPc: quickSettings.sparseSettings(for: pcId))
        let promoted = overrides.applying(onto: currentPerPc)
        let sparsePerPc = SparseStreamSettings.diff(from: global, to: promoted)
        quickSettings.updateSparse(for: pcId) { $0 = sparsePerPc }
        if let appId = activePictureStreamAppId, !appId.isEmpty {
            perGameStreamSettings.updateSparse(for: pcId, appId: appId, clearGameKnobs)
        }
    }

    private func replaceLiveOverrides(for pcId: String, remaining: SparseStreamSettings) {
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            if remaining.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = remaining
            }
            return copy
        }
    }
}

private extension StreamSettingKnob {
    var isAudioKnob: Bool {
        self == .audio || self == .soundStrategy
    }
}
