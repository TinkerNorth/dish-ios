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
        screen.notePictureOverlayInteraction()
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

    // MARK: - Input Ownership & Virtual Mouse (`D-99`, `D-113`, `LH-XPLAT-10`)

    internal func wireDesktopVirtualMouse() {
        desktopVirtualMouse.onPointerRel = { [weak self] dx, dy, buttons, scrollV, scrollH in
            self?.sendDesktopPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: scrollV, scrollH: scrollH)
        }
        desktopVirtualMouse.onKeyboard = { [weak self] down, hidUsage, modifiers in
            self?.sendDesktopKeyboard(down: down, hidUsage: hidUsage, modifiers: modifiers)
        }
        desktopVirtualMouse.onToggleKeyboard = { [weak self] in
            self?.onDesktopVirtualMouseToggleKeyboard?()
        }
    }

    @discardableResult
    func reconcileInputOwnership(tvOverlayOrShellFocused focusedOverride: Bool? = nil) -> InputOwnershipPlan {
        if let focusedOverride {
            tvOverlayOrShellFocused = focusedOverride
        }
        let activePcId = activePictureStreamPcId
        let isPlayActive = activePcId != nil
        let mode: SessionInputMode = activePcId.map { sessionInputMode(for: $0) } ?? .game
        let overlayBlocking = screen.pictureOverlayVisible
            || !screen.playOverlayStack.isEmpty
            || hardwareInput.overlayVisibleWord.get()
        let plan = resolveInputOwnership(InputOwnershipFacts(
            platform: platformFamily,
            isPlaySurfaceActive: isPlayActive,
            isSceneActive: isSceneActive,
            sessionMode: mode,
            overlayBlockingInput: overlayBlocking,
            shellHasModalOrFocus: platformFamily == .tvOS && tvOverlayOrShellFocused,
            hasPhysicalController: hasPhysicalControllerConnected,
            hasOnScreenPadBound: activePcId != nil && network.hub.bindings[onScreenSlotId] == activePcId
        ))
        pads.source.processor.setOwnershipMode(plan.padFeedMode)
        desktopVirtualMouse.setActive(plan.desktopVirtualMouseEnabled)
        return plan
    }

    func setTvOverlayOrShellFocused(_ focused: Bool) {
        _ = reconcileInputOwnership(tvOverlayOrShellFocused: focused)
    }

    func setDesktopVirtualMouseKeyboardHandler(_ handler: (@MainActor () -> Void)?) {
        onDesktopVirtualMouseToggleKeyboard = handler
    }

    func setSessionInputMode(_ mode: SessionInputMode, for pcId: String) {
        sessionInputModes.updateState { current in
            var next = current
            next[pcId] = mode
            return next
        }
        if pcId == activePictureStreamPcId {
            _ = reconcileInputOwnership()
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
            _ = reconcileInputOwnership()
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

    func sendDesktopTouch(_ contacts: [Protocol7Wire.TouchContact], to pcId: String? = nil) {
        guard !contacts.isEmpty, let target = resolveDesktopInputTarget(for: pcId) else { return }
        contacts.withUnsafeBufferPointer { target.sendTouch(contacts: $0) }
    }

    func sendDesktopPen(_ event: Protocol7Wire.PenEvent, to pcId: String? = nil) {
        guard let target = resolveDesktopInputTarget(for: pcId) else { return }
        target.sendPen(event)
    }

    func startHardwareKeyboardMouse() {
        let activePcId = activePictureStreamPcId
        refreshHardwareDesktopInputTarget(for: activePcId)
        hardwareInput.onKeyEvent = nil
        hardwareInput.onMouseEvent = nil
        hardwareInput.setOverlayVisible(screen.pictureOverlayVisible || !screen.playOverlayStack.isEmpty)
        hardwareInput.onToggleOverlayChord = { [weak self] in
            Task { @MainActor in
                self?.screen.togglePictureOverlay()
            }
        }
        hardwareInput.onEscapePressed = { [weak self] in
            Task { @MainActor in
                self?.screen.handlePlayOverlayBack(summonWhenEmpty: false)
            }
        }
        pads.source.processor.setPlayChordHandlers(
            onOverlayChord: { [weak self] in
                self?.screen.togglePictureOverlay()
            },
            onModeToggleChord: { [weak self] in
                self?.toggleSessionInputMode()
            },
            onDesktopActivity: { [weak self] in
                self?.desktopVirtualMouse.wake()
            }
        )
        hardwareInput.start()
        _ = reconcileInputOwnership()
    }

    func setHardwareOverlayVisible(_ visible: Bool) {
        hardwareInput.setOverlayVisible(visible)
        _ = reconcileInputOwnership()
    }

    func stopHardwareKeyboardMouse() {
        desktopVirtualMouse.stop()
        pads.source.processor.setPlayChordHandlers(onOverlayChord: nil, onModeToggleChord: nil)
        hardwareInput.onToggleOverlayChord = nil
        hardwareInput.onEscapePressed = nil
        hardwareInput.setOverlayVisible(false)
        hardwareInput.stop()
        hardwareInput.targetBox.store(nil)
        desktopTargetsByPc.removeAll()
        _ = reconcileInputOwnership(tvOverlayOrShellFocused: true)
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
        let effectiveId = resolveEffectivePcId(for: pcId)
        guard let mac = pcMacAddress(for: effectiveId) else {
            pressPlayAppTile(appId: appId, on: effectiveId, cardStaysInView: false)
            return
        }
        let lastIp = ConnectionHub.isMoonlight(effectiveId)
            ? network.moonlight.store.host(id: effectiveId)?.address
            : network.wifi.knownServer(effectiveId)?.ip
        wakingPcIdsSource.updateState { $0.union([effectiveId]) }
        Task { [weak self] in
            let awake = await WakeOnLan.wakeAndWait(macAddress: mac, lastKnownIp: lastIp) { [weak self] in
                await MainActor.run {
                    guard let self else { return false }
                    let live = self.network.hub.summary(effectiveId)?.live
                    return live == .ready || live == .connected
                }
            }
            self?.wakingPcIdsSource.updateState { $0.subtracting([effectiveId]) }
            if awake {
                self?.pressPlayAppTile(appId: appId, on: effectiveId, cardStaysInView: false)
            }
        }
    }

    /// Auto-probes a manually typed address as Satellite first, falling back to
    /// Moonlight if no Satellite responds (`AddByAddressSheet` `Auto` mode).
    @discardableResult
    func probeAndConnectHost(address: String, udpPort: String = "", prefillPin: String = "") -> Bool {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if addByAddress(trimmed, udpPort: udpPort, prefillPin: prefillPin) {
            return true
        }
        return connectCustomMoonlight(trimmed)
    }

    /// Resolves `preferredProtocol` override when both Satellite and Moonlight
    /// records exist for the same physical PC (matched by MAC or IP address).
    func resolveEffectivePcId(for pcId: String) -> String {
        guard let preferred = quickSettings.settings(for: pcId).preferredProtocol else { return pcId }
        let isCurrentlyMoonlight = ConnectionHub.isMoonlight(pcId)
        if (preferred == .moonlight && isCurrentlyMoonlight) || (preferred == .satellite && !isCurrentlyMoonlight) {
            return pcId
        }
        let peer = peerAddress(for: pcId, isMoonlight: isCurrentlyMoonlight)
        if preferred == .moonlight {
            return matchingMoonlightHostId(mac: peer.mac, ip: peer.ip) ?? pcId
        }
        return matchingSatelliteServerId(mac: peer.mac, ip: peer.ip) ?? pcId
    }

    /// True when the PC has both a paired Satellite record and a paired Moonlight record.
    func hasDualProtocolPeer(for pcId: String) -> Bool {
        let isMl = ConnectionHub.isMoonlight(pcId)
        let peer = peerAddress(for: pcId, isMoonlight: isMl)
        if isMl {
            return matchingSatelliteServerId(mac: peer.mac, ip: peer.ip) != nil
        }
        return matchingMoonlightHostId(mac: peer.mac, ip: peer.ip) != nil
    }

    private func peerAddress(for pcId: String, isMoonlight: Bool) -> (mac: String?, ip: String?) {
        let mac = pcMacAddress(for: pcId)
        let ip = isMoonlight ? network.moonlight.store.host(id: pcId)?.address : network.wifi.knownServer(pcId)?.ip
        return (mac, ip)
    }

    private func matchingMoonlightHostId(mac: String?, ip: String?) -> String? {
        network.moonlight.store.hosts().first { host in
            host.paired && addressesMatch(mac: mac, ip: ip, otherMac: host.macAddress, otherIp: host.address)
        }?.id
    }

    private func matchingSatelliteServerId(mac: String?, ip: String?) -> String? {
        network.wifi.rememberedServers.first { server in
            addressesMatch(mac: mac, ip: ip, otherMac: server.macAddress, otherIp: server.ip)
        }?.id
    }

    private func addressesMatch(mac: String?, ip: String?, otherMac: String?, otherIp: String?) -> Bool {
        if let mac, mac == otherMac {
            return true
        }
        if let ip, ip == otherIp {
            return true
        }
        return false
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
        let diag = screen.diagnosticTrackers(for: fact.id, lossPercent: liveStats.lossPercent)
        let inputs = StreamDiagnosticInputs(
            streamStartedSecondsAgo: diag.startedSecondsAgo,
            packetsReceived: liveStats.hasPicture ? 1 : 0,
            mediaPort: fact.state?.stream?.port ?? ProtocolConstants.defaultScreenPort,
            videoBlocked: fact.stats.videoBlocked,
            lossPercent: liveStats.lossPercent,
            highLossDurationSeconds: diag.highLossDurationSeconds,
            consecutiveDecodeFailures: diag.consecutiveDecodeFailures,
            activeCodec: liveStats.codec ?? fact.state?.stream?.video?.codec ?? "HEVC"
        )
        return StreamDiagnosticClassifier.classify(inputs)
    }

    func applyStreamDiagnosticFix(_ fix: StreamDiagnosticFix, for pcId: String) {
        switch fix {
        case .udpPortBlocked:
            reconnect(pcId)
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
}
