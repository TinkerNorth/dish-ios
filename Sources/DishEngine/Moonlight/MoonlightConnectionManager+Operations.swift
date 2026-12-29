// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import DishCore
import Foundation

/// Discovery, pairing, probe, memory, video, address-migration, and forget
/// operations delegating to `MoonlightConnectionManager`'s collaborators.
extension MoonlightConnectionManager {

    // MARK: - Discovery & Probing

    func rememberedHost(id: String) -> RememberedMoonlightHost? {
        memory.rememberedHost(id: id)
    }

    func isDiscovered(_ id: String) -> Bool {
        discoveryCoordinator.isDiscovered(id)
    }

    func adoptIdentity(_ identity: any MoonlightPairingIdentity) {
        pairingCoordinator.adoptIdentity(identity)
    }

    func awaitQuiet() async {
        await orchestrator.awaitQuiet()
    }

    package func startContinuousDiscovery() {
        discoveryCoordinator.startContinuousDiscovery()
    }

    package func stopContinuousDiscovery() {
        discoveryCoordinator.stopContinuousDiscovery()
    }

    package func restartContinuousDiscoveryIfActive() {
        discoveryCoordinator.restartContinuousDiscoveryIfActive()
    }

    package func startDiscovery() {
        discoveryCoordinator.startDiscovery()
    }

    package func cancelScan() {
        discoveryCoordinator.cancelScan()
    }

    func mergeDiscovered(_ host: MoonlightHost) {
        discoveryCoordinator.mergeDiscovered(host)
    }

    func probeEndpoint(host: String, port: UInt16) async -> AutoProbeHit? {
        await prober.probeEndpoint(host: host, port: port)
    }

    func addManualHost(_ address: String) {
        Task { @MainActor [weak self] in _ = await self?.addManualHostOutcome(address) }
    }

    func addManualHostOutcome(_ address: String) async -> MoonlightHost? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetHost: String
        let targetPort: UInt16
        switch parseHostAddress(trimmed) {
        case let .valid(resolved):
            targetHost = resolved.host
            targetPort = resolved.httpPort.map { UInt16(truncatingIfNeeded: $0) } ?? MoonlightProtocol.httpPort
        case .invalid:
            targetHost = trimmed
            targetPort = MoonlightProtocol.httpPort
        }
        let endpoint = MoonlightEndpoint(address: targetHost, httpPort: targetPort)
        guard let info = await prober.plainServerInfo(endpoint), !Task.isCancelled else {
            if !Task.isCancelled {
                emit(.noHostAnswered(address: trimmed))
            }
            return nil
        }
        let host = MoonlightHost(
            name: info.hostname.isEmpty ? targetHost : info.hostname,
            address: targetHost,
            httpPort: info.externalPort ?? targetPort,
            httpsPort: info.httpsPort ?? MoonlightProtocol.httpsPort,
            uniqueId: info.uniqueId,
            manual: true
        )
        discoveryCoordinator.mergeDiscovered(host)
        memory.rememberInterest(host)
        memory.keepFirstUniqueId(host.id, info)
        return host
    }

    func probe(_ host: MoonlightHost) async -> MoonlightProbe {
        await prober.probe(
            host,
            epoch: epochOf(host.id),
            isForgotten: { forgottenSince($0, $1) },
            keepFirstUniqueId: { memory.keepFirstUniqueId($0, $1) }
        )
    }

    func fetchAppList(_ host: MoonlightHost) async -> [MoonlightApp]? {
        await prober.fetchAppList(host)
    }

    func isPaired(_ host: MoonlightHost) async -> Bool {
        await prober.isPaired(host)
    }

    func noteFacts(_ hostId: String, _ info: MoonlightServerInfo) {
        prober.noteFacts(hostId, info)
    }

    // MARK: - Pairing & Memory

    func pairHost(_ host: MoonlightHost) async -> Bool {
        await pairingCoordinator.pairHost(
            host,
            epoch: epochOf(host.id),
            isForgotten: { forgottenSince($0, $1) },
            emit: { emit($0) }
        )
    }

    func cancelPairing(hostId: String) {
        pairingCoordinator.cancelPairing(hostId: hostId)
    }

    static func asciiFromHex(_ hex: String) -> String? {
        MoonlightPairingCoordinator.asciiFromHex(hex)
    }

    static func rikeyId(from bytes: Data) -> Int32 {
        MoonlightSessionOrchestrator.rikeyId(from: bytes)
    }

    func rememberInterest(_ host: MoonlightHost) {
        memory.rememberInterest(host)
    }

    func rememberInterest(hostId: String) {
        guard let host = hostFor(hostId) else { return }
        memory.rememberInterest(host)
    }

    func rememberApp(hostId: String, appId: String, appName: String) {
        memory.rememberApp(hostId: hostId, appId: appId, appName: appName) { hostFor(hostId) }
    }

    func rememberedEmulatedType(hostId: String) -> UInt8 {
        memory.rememberedEmulatedType(hostId: hostId)
    }

    func setEmulatedType(hostId: String, type: UInt8) {
        memory.setEmulatedType(hostId: hostId, type: type)
    }

    package func rememberedAppId(hostId: String) -> String {
        memory.rememberedAppId(hostId: hostId)
    }

    package func rememberedAppName(hostId: String) -> String {
        memory.rememberedAppName(hostId: hostId)
    }

    func rememberBinding(slotId: String, hostId: String, controllerType: Int) {
        memory.rememberBinding(slotId: slotId, hostId: hostId, controllerType: controllerType)
    }

    func forgetBinding(slotId: String) {
        memory.forgetBinding(slotId: slotId)
    }

    func rememberPaired(
        _ host: MoonlightHost,
        appId: String? = nil,
        appName: String? = nil,
        paired: Bool,
        answeredUniqueId: String = ""
    ) {
        memory.rememberPaired(host, appId: appId, appName: appName, paired: paired, answeredUniqueId: answeredUniqueId)
    }

    func publishRemembered() {
        memory.publishRemembered()
    }

    // MARK: - Sessions & Video

    func applyDesired(_ desired: [String: [MoonlightPadRequest]]) {
        orchestrator.applyDesired(desired)
    }

    func retrySessions(hostId: String? = nil) {
        orchestrator.retrySessions(hostId: hostId)
    }

    func resumeInForeground() {
        orchestrator.resumeInForeground()
    }

    func disconnect(hostId: String, suppressAutoReconnect: Bool = false) {
        orchestrator.disconnect(hostId: hostId, suppressAutoReconnect: suppressAutoReconnect)
    }

    func stopSessionsForBackground() {
        orchestrator.stopSessionsForBackground()
    }

    func quitHostApp(_ host: MoonlightHost) {
        orchestrator.quitHostApp(host)
    }

    package func fetchAppAsset(for hostId: String, appId: String) async -> Data? {
        guard let host = hostFor(hostId) else { return nil }
        return await prober.fetchAppAsset(for: host, appId: appId)
    }

    package func startVideoStream(hostId: String, appId: String) {
        orchestrator.startVideoStream(hostId: hostId, appId: appId)
    }

    package func reconfigureLiveVideoStream(hostId: String) {
        orchestrator.reconfigureLiveVideoStream(hostId: hostId)
    }

    package func stopVideoStream(hostId: String) {
        orchestrator.stopVideoStream(hostId: hostId)
    }

    package var activeVideoFrameSource: PictureFrameSource? {
        videoHost.activeVideoFrameSource
    }

    package func activeVideoFormatBox() -> VideoFormatDescriptionBox? {
        videoHost.activeVideoFormatBox()
    }

    package func activeVideoFormatDescription() -> CMVideoFormatDescription? {
        videoHost.activeVideoFormatDescription()
    }

    package func takeLatestDecodedVideoFrame() -> DecodedPictureFrame? {
        videoHost.takeLatestDecodedVideoFrame()
    }

    package func activeVideoDisplaySignal() -> (refreshHz: Int, isHdr10: Bool)? {
        videoHost.activeVideoDisplaySignal()
    }

    package func liveVideoStats() -> ScreenStreamStats {
        videoHost.liveVideoStats()
    }

    package func activeVideoTelemetrySnapshot() -> ScreenTelemetrySnapshot {
        videoHost.activeVideoTelemetrySnapshot()
    }

    package var isLocalAudioMuted: Bool {
        videoHost.isLocalAudioMuted
    }

    package func setLocalAudioMuted(_ muted: Bool) {
        videoHost.setLocalAudioMuted(muted)
    }

    package func audioHealthSnapshot() -> AudioHealthMetrics {
        videoHost.audioHealthSnapshot()
    }

    // MARK: - Address Migration & Forget

    @discardableResult
    func updateRememberedAddress(id: String, address: String, httpPort: UInt16) -> String? {
        guard var record = store.host(id: id) else { return nil }
        let newId = MoonlightHostStore.hostId(address: address)
        if newId != id, store.host(id: newId) != nil {
            return nil
        }
        let endpointChanged = record.address != address || record.httpPort != httpPort
        if newId != id, !prober.gateway.migratePin(from: id, to: newId) {
            prober.gateway.forgetPin(hostId: id)
        }
        if newId != id {
            prober.migrateHost(from: id, to: newId)
        } else {
            prober.clearVerified(id)
        }
        if endpointChanged {
            bumpEpoch(for: id)
            if let pooled = removeConnection(for: id) {
                pooled.teardown()
            }
            orchestrator.attempts.removeValue(forKey: id)
            discoveryCoordinator.removeDiscovered(matching: [id, newId])
            publishSessionHosts()
        }
        record.id = newId
        record.address = address
        record.httpPort = httpPort
        memory.migrateHostRecord(from: id, to: newId, record: record)
        return newId
    }

    func forget(hostId: String) {
        orchestrator.serialized { [weak self] in await self?.forgetNow(hostId) }
    }

    private func forgetNow(_ id: String) async {
        bumpEpoch(for: id)
        let host = hostFor(id)
        if let conn = connections[id] {
            let live = conn.isStreaming
            orchestrator.attempts[id]?.launched = false
            for pad in conn.pads {
                _ = conn.releasePad(pad.slotId)
            }
            await orchestrator.run(conn.apply(.stopRequested), on: conn)
            if live, let host {
                _ = await prober.cancelHostApp(host)
            }
        }
        prober.gateway.forgetPin(hostId: id)
        prober.forgetHost(id)
        _ = removeConnection(for: id)
        orchestrator.clearHostState(id)
        discoveryCoordinator.removeDiscovered(matching: [id])
        bumpEpoch(for: id)
        memory.removeHostAndBindings(id: id)
        publishSessionHosts()
        notifyPoolChanged()
    }
}
