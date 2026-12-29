// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Production `ScreenRestGateway` backed by `WifiConnectionManager`,
/// `SatelliteScreenHTTPClient`, and `SatelliteMultiStreamHTTPClient`.
/// Lives strictly in `Sources/DishEngine/Network/` (`ERR-R4-W11`).
@MainActor
package final class WifiScreenRestGateway: ScreenRestGateway {
    private weak var wifi: WifiConnectionManager?
    private let screenClient: SatelliteScreenHTTPClient
    private let multiStreamClient: SatelliteMultiStreamHTTPClient

    package init(
        wifi: WifiConnectionManager,
        screenClient: SatelliteScreenHTTPClient,
        multiStreamClient: SatelliteMultiStreamHTTPClient
    ) {
        self.wifi = wifi
        self.screenClient = screenClient
        self.multiStreamClient = multiStreamClient
    }

    package func linkInfo(for pcId: String) -> ScreenHostLinkInfo {
        guard let wifi else { return ScreenHostLinkInfo(pcName: pcId) }
        let conn = wifi.get(pcId)
        let name = wifi.knownServer(pcId)?.name ?? pcId
        return ScreenHostLinkInfo(
            hasLiveSession: conn?.hasLiveSession ?? false,
            screenGranted: conn?.screenGranted ?? false,
            sessionRevision: conn?.sessionRevision ?? 0,
            hostIp: conn?.server.ip ?? "",
            pcName: name,
            hostScreenCapabilities: conn?.hostScreenCapabilities ?? ServerHostScreenCapabilities(),
            hostSoundCapabilities: conn?.hostSoundCapabilities ?? ServerHostSoundCapabilities()
        )
    }

    package func speaksProtocol8(for pcId: String) -> Bool {
        wifi?.speaksProtocol8(for: pcId) ?? false
    }

    package func pairingKeyData(for pcId: String) -> Data? {
        wifi?.pairingKeyData(for: pcId)
    }

    package func connectedGrantedPcIds() -> [String] {
        guard let wifi else { return [] }
        return wifi.connections.compactMap { pcId, conn in
            conn.hasLiveSession && conn.screenGranted ? pcId : nil
        }
    }

    package func requestConnectIfKnown(pcId: String) {
        guard let wifi, let server = wifi.knownServer(pcId) else { return }
        wifi.connect(to: server, intent: .userInitiated)
    }

    package func markScreenRevoked(for pcId: String) {
        guard let wifi else { return }
        let conn = wifi.connections[pcId]
        conn?.screenGranted = false
        wifi.screenGrants.recordGrant(false, for: pcId)
        wifi.onScreenGrantChanged?(pcId, false, conn?.screenDenyReason)
    }

    package func fetchScreen(for pcId: String, acceptLanguage: String? = nil) async -> ScreenStateResponse {
        guard let ctx = liveContext(for: pcId) else { return ScreenStateResponse() }
        let response = await screenClient.getScreen(
            ip: ctx.ip,
            port: ctx.port,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof,
            acceptLanguage: acceptLanguage
        )
        handleScreenResponse(response, for: pcId, conn: ctx.conn)
        return response
    }

    package func writeScreen(
        for pcId: String,
        request: ScreenWriteRequest,
        acceptLanguage: String? = nil
    ) async -> ScreenStateResponse {
        guard let ctx = liveContext(for: pcId) else { return ScreenStateResponse() }
        let response = await screenClient.postScreen(
            ip: ctx.ip,
            port: ctx.port,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof,
            request: request,
            acceptLanguage: acceptLanguage
        )
        handleScreenResponse(response, for: pcId, conn: ctx.conn)
        return response
    }

    @discardableResult
    package func sendScreenStopBeforeClose(
        for pcId: String,
        request: ScreenWriteRequest,
        acceptLanguage: String? = nil
    ) -> Task<Void, Never>? {
        guard let wifi, let ctx = liveContext(for: pcId) else { return nil }
        let client = screenClient
        let previous = wifi.pendingBackgroundStops[pcId]
        let task = Task.detached(priority: .userInitiated) {
            await previous?.value
            _ = await client.postScreen(
                ip: ctx.ip,
                port: ctx.port,
                deviceId: ctx.deviceId,
                hmacProof: ctx.proof,
                request: request,
                acceptLanguage: acceptLanguage
            )
        }
        wifi.pendingBackgroundStops[pcId] = task
        return task
    }

    package func closeScreenApp(
        _ appId: String,
        on pcId: String,
        force: Bool = false,
        acceptLanguage: String? = nil
    ) async -> ScreenStateResponse {
        guard let ctx = liveContext(for: pcId) else { return ScreenStateResponse() }
        let response = await screenClient.deleteScreenApp(
            ip: ctx.ip,
            port: ctx.port,
            appId: appId,
            force: force,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof,
            acceptLanguage: acceptLanguage
        )
        handleScreenResponse(response, for: pcId, conn: ctx.conn)
        return response
    }

    package func fetchScreenTargets(for pcId: String) async -> ScreenTargetsResponse {
        guard let ctx = liveContext(for: pcId) else { return ScreenTargetsResponse() }
        let response = await screenClient.getScreenTargets(
            ip: ctx.ip,
            port: ctx.port,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof
        )
        if response.verdict == .unauthorized || isTerminalAuthCode(response.code) {
            wifi?.handleTerminalAuth(pcId, loud: false)
        }
        return response
    }

    package func startScreenTargetsPolling(
        for pcId: String,
        intervalNs: UInt64 = 2_000_000_000,
        onUpdate: @escaping @MainActor (ScreenTargetsResponse) -> Void
    ) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let response = await fetchScreenTargets(for: pcId)
                guard !Task.isCancelled else { return }
                onUpdate(response)
                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }
    }

    package func fetchScreenLibrary(
        for pcId: String,
        ifNoneMatch: String? = nil,
        acceptLanguage: String? = nil
    ) async -> ScreenLibraryResponse {
        guard let ctx = liveContext(for: pcId) else { return ScreenLibraryResponse() }
        let response = await screenClient.getScreenLibrary(
            ip: ctx.ip,
            port: ctx.port,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof,
            acceptLanguage: acceptLanguage,
            ifNoneMatch: ifNoneMatch
        )
        if response.verdict == .unauthorized || isTerminalAuthCode(response.code) {
            wifi?.handleTerminalAuth(pcId, loud: false)
        }
        return response
    }

    package func fetchScreenAppArt(
        for pcId: String,
        appId: String,
        kind: AppArtKind = .cover,
        ifNoneMatch: String? = nil
    ) async -> AppArtworkFetchResult {
        guard let wifi, let server = wifi.connections[pcId]?.server ?? wifi.knownServer(pcId) else {
            return AppArtworkFetchResult()
        }
        let proof = wifi.proofFor(pcId)
        guard !proof.isEmpty else { return AppArtworkFetchResult() }
        return await screenClient.getScreenAppArt(
            ip: server.ip,
            port: server.httpPort,
            appId: appId,
            kind: kind,
            deviceId: wifi.deviceId,
            hmacProof: proof,
            ifNoneMatch: ifNoneMatch
        )
    }

    private struct LiveContext {
        let conn: WifiConnection
        let ip: String
        let port: Int
        let deviceId: String
        let proof: String
    }

    private func liveContext(for pcId: String) -> LiveContext? {
        guard let wifi, let conn = wifi.connections[pcId], conn.hasLiveSession else { return nil }
        return LiveContext(
            conn: conn,
            ip: conn.server.ip,
            port: conn.server.httpPort,
            deviceId: wifi.deviceId,
            proof: wifi.proofFor(pcId)
        )
    }

    private func handleScreenResponse(_ response: ScreenStateResponse, for pcId: String, conn: WifiConnection) {
        guard let wifi else { return }
        if response.unauthorized || response.verdict == .unauthorized {
            wifi.handleTerminalAuth(pcId, loud: false)
            return
        }
        if response.screenNotGranted {
            markScreenRevoked(for: pcId)
            return
        }
        guard response.httpStatus == 200 else { return }
        conn.lastScreenEpoch = response.epoch
        if !response.apps.isEmpty {
            wifi.screenGrants.recordApps(response.apps, for: pcId)
        }
    }

    private func handleMultiStreamAuth(
        _ response: MultiStreamActionResponseDto,
        for pcId: String
    ) {
        guard let wifi else { return }
        if response.unauthorized || response.verdict == .unauthorized {
            wifi.handleTerminalAuth(pcId, loud: false)
            return
        }
        if response.screenNotGranted {
            markScreenRevoked(for: pcId)
        }
    }
}

package extension WifiScreenRestGateway {
    func fetchScreenStreams(for pcId: String) async -> ScreenStreamsRosterResponseDto {
        guard let ctx = liveContext(for: pcId) else { return ScreenStreamsRosterResponseDto() }
        let response = await multiStreamClient.getScreenStreams(
            ip: ctx.ip,
            port: ctx.port,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof
        )
        if response.verdict == .unauthorized || isTerminalAuthCode(response.code) {
            wifi?.handleTerminalAuth(pcId, loud: false)
        }
        return response
    }

    func fetchScreenDisplays(for pcId: String) async -> ScreenDisplaysResponseDto {
        guard let ctx = liveContext(for: pcId) else { return ScreenDisplaysResponseDto() }
        let response = await multiStreamClient.getScreenDisplays(
            ip: ctx.ip,
            port: ctx.port,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof
        )
        if response.verdict == .unauthorized || isTerminalAuthCode(response.code) {
            wifi?.handleTerminalAuth(pcId, loud: false)
        }
        return response
    }

    func createScreenStream(
        for pcId: String,
        request: CreateStreamRequestDto,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        guard let ctx = liveContext(for: pcId) else { return MultiStreamActionResponseDto() }
        let response = await multiStreamClient.postScreenStream(
            ip: ctx.ip,
            port: ctx.port,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof,
            request: request,
            acceptLanguage: acceptLanguage
        )
        handleMultiStreamAuth(response, for: pcId)
        return response
    }

    func patchScreenStream(
        for pcId: String,
        streamId: String,
        request: PatchStreamRequestDto,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        guard let ctx = liveContext(for: pcId) else { return MultiStreamActionResponseDto() }
        let response = await multiStreamClient.patchScreenStream(
            ip: ctx.ip,
            port: ctx.port,
            streamId: streamId,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof,
            request: request,
            acceptLanguage: acceptLanguage
        )
        handleMultiStreamAuth(response, for: pcId)
        return response
    }

    func deleteScreenStream(
        for pcId: String,
        streamId: String,
        stopApp: Bool = false,
        acceptLanguage: String? = nil
    ) async -> MultiStreamActionResponseDto {
        guard let ctx = liveContext(for: pcId) else { return MultiStreamActionResponseDto() }
        let response = await multiStreamClient.deleteScreenStream(
            ip: ctx.ip,
            port: ctx.port,
            streamId: streamId,
            stopApp: stopApp,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof,
            acceptLanguage: acceptLanguage
        )
        handleMultiStreamAuth(response, for: pcId)
        return response
    }

    func updateStreamInputPolicy(
        for pcId: String,
        streamId: String,
        policy: StreamInputPolicyDto
    ) async -> MultiStreamActionResponseDto {
        guard let ctx = liveContext(for: pcId) else { return MultiStreamActionResponseDto() }
        let response = await multiStreamClient.postStreamInputPolicy(
            ip: ctx.ip,
            port: ctx.port,
            streamId: streamId,
            policy: policy,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof
        )
        handleMultiStreamAuth(response, for: pcId)
        return response
    }

    func setRosterPanicMute(for pcId: String, muted: Bool) async -> MultiStreamActionResponseDto {
        guard let ctx = liveContext(for: pcId) else { return MultiStreamActionResponseDto() }
        let response = await multiStreamClient.postRosterPanicMute(
            ip: ctx.ip,
            port: ctx.port,
            muted: muted,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof
        )
        handleMultiStreamAuth(response, for: pcId)
        return response
    }

    func sendScreenStreamDeleteBeforeClose(
        for pcId: String,
        streamId: String,
        acceptLanguage: String? = nil
    ) {
        guard let wifi, let ctx = liveContext(for: pcId) else { return }
        let client = multiStreamClient
        let previous = wifi.pendingBackgroundStops[pcId]
        wifi.pendingBackgroundStops[pcId] = Task {
            _ = await previous?.value
            _ = await client.deleteScreenStream(
                ip: ctx.ip,
                port: ctx.port,
                streamId: streamId,
                stopApp: false,
                deviceId: ctx.deviceId,
                hmacProof: ctx.proof,
                acceptLanguage: acceptLanguage
            )
        }
    }

    func setCastOverlayMode(_ mode: CastOverlayMode, on pcId: String) async -> Bool {
        guard let ctx = liveContext(for: pcId) else { return false }
        return await multiStreamClient.postCastOverlay(
            ip: ctx.ip,
            port: ctx.port,
            mode: mode,
            deviceId: ctx.deviceId,
            hmacProof: ctx.proof
        )
    }
}
