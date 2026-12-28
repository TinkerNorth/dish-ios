// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// D-98..D-102 multi-protocol, Game/Desktop mode, Wake-on-LAN, 6-control Stream
/// Quick Settings, `Off | Compact | Full` Telemetry HUD, hardware KBM, and
/// actionable single-fix diagnostic intents on `AppModel`.
package extension AppModel {

    // MARK: - Telemetry HUD Mode (`Off | Compact | Full`, D-101)

    var telemetryHudMode: TelemetryHudMode {
        streaming.state.telemetryHudMode
    }

    func setTelemetryHudMode(_ mode: TelemetryHudMode) {
        streaming.setTelemetryHudMode(mode)
        screen.notePictureOverlayInteraction()
    }

    func cyclePictureTelemetryHudMode() {
        setTelemetryHudMode(streaming.state.telemetryHudMode.next)
    }

    // MARK: - Game Mode vs Desktop Mode (`D-99`)

    var desktopTouchStyle: DesktopTouchStyle {
        desktopTouchStyleSource.state
    }

    func setDesktopTouchStyle(_ style: DesktopTouchStyle) {
        guard desktopTouchStyleSource.state != style else { return }
        desktopTouchStyleSource.updateState { _ in style }
    }

    func sessionInputMode(for pcId: String) -> SessionInputMode {
        if let explicit = sessionInputModes.state[pcId] {
            return explicit
        }
        if ConnectionHub.isMoonlight(pcId), network.moonlight.activeVideoHostId == pcId {
            let name = network.moonlight.activeVideoAppName ?? ""
            return name.localizedCaseInsensitiveContains("desktop") ? .desktop : .game
        }
        if let hostMode = screen.snapshot(for: pcId).state?.sessionMode {
            return hostMode
        }
        let appId = screen.snapshot(for: pcId).state?.app?.id
        return appId == ScreenDecisions.desktopAppId ? .desktop : .game
    }

    func setSessionInputMode(_ mode: SessionInputMode, for pcId: String) {
        sessionInputModes.updateState { current in
            var next = current
            next[pcId] = mode
            return next
        }
        if pcId == activePictureStreamPcId {
            pads.source.processor.setGamepadForwardingSuppressed(mode == .desktop)
            refreshHardwareDesktopInputTarget(for: pcId)
        }
        if let client = network.wifi.get(pcId)?.client {
            client.sendSessionMode(Protocol7Wire.SessionModeMessage(mode: mode))
        }
        screen.notePictureOverlayInteraction()
    }

    func clearExplicitSessionInputMode(for pcId: String) {
        guard sessionInputModes.state[pcId] != nil else { return }
        sessionInputModes.updateState { current in
            var next = current
            next.removeValue(forKey: pcId)
            return next
        }
        if pcId == activePictureStreamPcId {
            pads.source.processor.setGamepadForwardingSuppressed(sessionInputMode(for: pcId) == .desktop)
            refreshHardwareDesktopInputTarget(for: pcId)
        }
    }

    func toggleSessionInputMode(for pcId: String? = nil) {
        guard let targetId = pcId ?? activePictureStreamPcId else { return }
        setSessionInputMode(sessionInputMode(for: targetId).toggled, for: targetId)
    }

    // MARK: - Protocol 7 & Moonlight Desktop Input (`D-99`)

    func sendDesktopKeyboard(down: Bool, hidUsage: UInt16, modifiers: UInt8 = 0, to pcId: String? = nil) {
        guard let target = resolveDesktopInputTarget(for: pcId) else { return }
        target.sendKeyboard(down: down, hidUsage: hidUsage, modifiers: modifiers)
    }

    func sendDesktopText(_ text: String, to pcId: String? = nil) {
        guard !text.isEmpty, let target = resolveDesktopInputTarget(for: pcId) else { return }
        target.sendText(text)
    }

    func sendDesktopPointerAbs(xNorm: Float, yNorm: Float, buttons: UInt8 = 0, to pcId: String? = nil) {
        guard let target = resolveDesktopInputTarget(for: pcId) else { return }
        target.sendPointerAbs(xNorm: xNorm, yNorm: yNorm, buttons: buttons)
    }

    func sendDesktopPointerRel(
        dx: Int16,
        dy: Int16,
        buttons: UInt8 = 0,
        scrollV: Int16 = 0,
        scrollH: Int16 = 0,
        to pcId: String? = nil
    ) {
        guard let target = resolveDesktopInputTarget(for: pcId) else { return }
        target.sendPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: scrollV, scrollH: scrollH)
    }

    func sendDesktopPen(_ event: Protocol7Wire.PenEvent, to pcId: String? = nil) {
        guard let targetId = pcId ?? activePictureStreamPcId else { return }
        network.wifi.get(targetId)?.client?.sendPen(event)
    }

    func startHardwareKeyboardMouse() {
        let activePcId = activePictureStreamPcId
        if let activePcId {
            pads.source.processor.setGamepadForwardingSuppressed(sessionInputMode(for: activePcId) == .desktop)
        }
        refreshHardwareDesktopInputTarget(for: activePcId)
        hardwareInput.onKeyEvent = nil
        hardwareInput.onMouseEvent = nil
        hardwareInput.start()
    }

    func stopHardwareKeyboardMouse() {
        pads.source.processor.setGamepadForwardingSuppressed(false)
        hardwareInput.stop()
        hardwareInput.targetBox.store(nil)
        desktopTargetsByPc.removeAll()
    }

    private func refreshHardwareDesktopInputTarget(for pcId: String?) {
        hardwareInput.targetBox.store(resolveDesktopInputTarget(for: pcId))
    }

    private func resolveDesktopInputTarget(for pcId: String?) -> DesktopInputTarget? {
        guard let targetId = pcId ?? activePictureStreamPcId else { return nil }
        if let client = network.wifi.get(targetId)?.client {
            if let existing = desktopTargetsByPc[targetId], existing.matches(satellite: client) {
                return existing
            }
            let created = DesktopInputTarget(satellite: client)
            desktopTargetsByPc[targetId] = created
            return created
        }
        if let mlSession = moonlightControlSession(for: targetId) {
            if let existing = desktopTargetsByPc[targetId], existing.matches(moonlight: mlSession) {
                return existing
            }
            let created = DesktopInputTarget(moonlight: mlSession)
            desktopTargetsByPc[targetId] = created
            return created
        }
        desktopTargetsByPc.removeValue(forKey: targetId)
        return nil
    }

    private func moonlightControlSession(for pcId: String) -> MoonlightControlSession? {
        guard ConnectionHub.isMoonlight(pcId) else { return nil }
        return network.moonlight.attempts[pcId]?.session as? MoonlightControlSession
    }

    // MARK: - Stream Quick Settings (`D-101`, `D-103`)

    func quickSettings(for pcId: String) -> StreamQuickSettings {
        quickSettings.settings(for: pcId, inheriting: globalStreamSettings.settings)
    }

    func updateQuickSettings(for pcId: String, _ mutate: (inout StreamQuickSettings) -> Void) {
        quickSettings.update(for: pcId, inheriting: globalStreamSettings.settings, mutate)
    }

    func resetQuickSettings(for pcId: String) {
        quickSettings.reset(for: pcId)
    }

    func switchActivePictureApp(_ appId: String) {
        if let mlHostId = network.moonlight.activeVideoHostId {
            if appId != network.moonlight.activeVideoAppId {
                clearLiveSessionOverrides(for: mlHostId)
            }
            network.moonlight.startVideoStream(hostId: mlHostId, appId: appId)
            return
        }
        guard let pcId = screen.activePicturePcId else { return }
        pressPlayAppTile(appId: appId, on: pcId, cardStaysInView: false)
    }

    func applyActivePictureDiagnosticFix(_ fix: StreamDiagnosticFix) {
        guard let pcId = activePictureStreamPcId else { return }
        applyStreamDiagnosticFix(fix, for: pcId)
    }

    func pcHasLearnedMac(for pcId: String) -> Bool {
        pcMacAddress(for: pcId) != nil
    }

    func isWakingPc(_ pcId: String) -> Bool {
        wakingPcIdsSource.state.contains(pcId)
    }

    // MARK: - Wake-on-LAN & Sleep (`D-101`)

    var wakingPcIds: Set<String> {
        wakingPcIdsSource.state
    }

    func pcMacAddress(for pcId: String) -> String? {
        if ConnectionHub.isMoonlight(pcId) {
            return network.moonlight.store.host(id: pcId)?.macAddress
                ?? network.moonlight.discoveredHosts.first(where: { $0.id == pcId })?.macAddress
        }
        return network.wifi.knownServer(pcId)?.macAddress
    }

    func wakePc(_ pcId: String) {
        guard let mac = pcMacAddress(for: pcId) else { return }
        let lastIp = ConnectionHub.isMoonlight(pcId)
            ? network.moonlight.store.host(id: pcId)?.address
            : network.wifi.knownServer(pcId)?.ip
        wakingPcIdsSource.updateState { $0.union([pcId]) }
        Task { [weak self] in
            let awake = await WakeOnLan.wakeAndWait(macAddress: mac, lastKnownIp: lastIp) { [weak self] in
                await MainActor.run {
                    guard let self else { return false }
                    if let summary = self.network.hub.summary(pcId) {
                        return summary.live == .ready || summary.live == .connected
                    }
                    return false
                }
            }
            self?.wakingPcIdsSource.updateState { $0.subtracting([pcId]) }
            if awake {
                self?.connect(pcId)
            }
        }
    }

    func wakeAndPlay(pcId: String, appId: String) {
        guard let mac = pcMacAddress(for: pcId) else {
            pressPlayAppTile(appId: appId, on: pcId, cardStaysInView: false)
            return
        }
        let lastIp = network.wifi.knownServer(pcId)?.ip
        wakingPcIdsSource.updateState { $0.union([pcId]) }
        Task { [weak self] in
            let awake = await WakeOnLan.wakeAndWait(macAddress: mac, lastKnownIp: lastIp) { [weak self] in
                await MainActor.run {
                    guard let self else { return false }
                    let live = self.network.hub.summary(pcId)?.live
                    return live == .ready || live == .connected
                }
            }
            self?.wakingPcIdsSource.updateState { $0.subtracting([pcId]) }
            if awake {
                self?.pressPlayAppTile(appId: appId, on: pcId, cardStaysInView: false)
            }
        }
    }

    func sleepPc(_ pcId: String) {
        guard !ConnectionHub.isMoonlight(pcId),
              let server = network.wifi.knownServer(pcId) else { return }
        let proof = network.wifi.proofFor(pcId)
        guard !proof.isEmpty else { return }
        let http = network.wifi.http
        let deviceId = network.wifi.deviceId
        Task {
            _ = await http.postHostSleep(ip: server.ip, port: server.httpPort, deviceId: deviceId, hmacProof: proof)
        }
    }

    // MARK: - LAN Host Deduplication (`D-98`)

    func deduplicatedDiscoveredHosts() -> [DeduplicatedHost] {
        var candidates: [DiscoveredHostCandidate] = []
        for server in network.wifi.discoveredServers {
            let paired = network.wifi.rememberedServers.contains { $0.id == server.id }
            candidates.append(DiscoveredHostCandidate(
                id: server.id,
                name: server.name,
                ip: server.ip,
                macAddress: server.macAddress,
                protocolKind: .satellite,
                softwareKind: .satellite,
                paired: paired,
                preferredOverride: quickSettings.settings(for: server.id).preferredProtocol
            ))
        }
        for host in network.moonlight.discoveredHosts {
            let paired = network.moonlight.store.host(id: host.id)?.paired == true
            candidates.append(DiscoveredHostCandidate(
                id: host.id,
                name: host.name,
                ip: host.address,
                macAddress: host.macAddress,
                protocolKind: .moonlight,
                softwareKind: host.vendorKind,
                paired: paired,
                preferredOverride: quickSettings.settings(for: host.id).preferredProtocol
            ))
        }
        return deduplicateDiscoveredHosts(candidates)
    }

    // MARK: - Actionable Single-Fix Diagnostics (`D-102`)

    func activeStreamDiagnosticFix(for fact: PcScreenFact) -> StreamDiagnosticFix? {
        let liveStats = screen.telemetry.rawStats(for: fact.id)
        let inputs = StreamDiagnosticInputs(
            streamStartedSecondsAgo: 0,
            packetsReceived: liveStats.hasPicture ? 1 : 0,
            mediaPort: fact.state?.stream?.port ?? ProtocolConstants.defaultScreenPort,
            videoBlocked: fact.stats.videoBlocked,
            lossPercent: liveStats.lossPercent,
            highLossDurationSeconds: liveStats.lossPercent > StreamDiagnosticClassifier.sustainedLossThresholdPercent ? 5.0 : 0,
            consecutiveDecodeFailures: 0,
            activeCodec: liveStats.codec ?? fact.state?.stream?.video?.codec ?? "HEVC"
        )
        return StreamDiagnosticClassifier.classify(inputs)
    }

    func applyStreamDiagnosticFix(_ fix: StreamDiagnosticFix, for pcId: String) {
        switch fix {
        case .udpPortBlocked:
            reconnect(pcId)
        case .headlessDisplayOff:
            updateQuickSettings(for: pcId) { $0.virtualDisplay = true }
            showScreenHere(on: pcId)
        case .sustainedPacketLoss:
            updateQuickSettings(for: pcId) { $0.bitrate = $0.bitrate.steppedDown }
            showScreenHere(on: pcId)
        case .decoderFallbackToH264:
            updateQuickSettings(for: pcId) { $0.codec = .h264 }
            showScreenHere(on: pcId)
        }
    }
}
