// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Narrow session-state snapshot queried by Screen coordinators without reaching
/// into `WifiConnectionManager` or `WifiConnection` internals.
package struct ScreenHostLinkInfo: Equatable, Sendable {
    package let hasLiveSession: Bool
    package let screenGranted: Bool
    package let sessionRevision: UInt64
    package let hostIp: String
    package let pcName: String
    package let hostScreenCapabilities: ServerHostScreenCapabilities
    package let hostSoundCapabilities: ServerHostSoundCapabilities

    package init(
        hasLiveSession: Bool = false,
        screenGranted: Bool = false,
        sessionRevision: UInt64 = 0,
        hostIp: String = "",
        pcName: String = "",
        hostScreenCapabilities: ServerHostScreenCapabilities = ServerHostScreenCapabilities(),
        hostSoundCapabilities: ServerHostSoundCapabilities = ServerHostSoundCapabilities()
    ) {
        self.hasLiveSession = hasLiveSession
        self.screenGranted = screenGranted
        self.sessionRevision = sessionRevision
        self.hostIp = hostIp
        self.pcName = pcName
        self.hostScreenCapabilities = hostScreenCapabilities
        self.hostSoundCapabilities = hostSoundCapabilities
    }
}

/// Protocol seam abstracting Satellite Protocol 6/7/8 screen & multi-stream
/// control-plane REST calls and host-link metadata so Screen coordinators test
/// deterministically in < 1 ms without TLS sockets or `WifiConnectionManager`.
@MainActor
package protocol ScreenRestGateway: AnyObject {
    func linkInfo(for pcId: String) -> ScreenHostLinkInfo
    func speaksProtocol8(for pcId: String) -> Bool
    func pairingKeyData(for pcId: String) -> Data?
    func connectedGrantedPcIds() -> [String]
    func requestConnectIfKnown(pcId: String)
    func markScreenRevoked(for pcId: String)

    func fetchScreen(for pcId: String, acceptLanguage: String?) async -> ScreenStateResponse
    func writeScreen(for pcId: String, request: ScreenWriteRequest, acceptLanguage: String?) async -> ScreenStateResponse
    @discardableResult
    func sendScreenStopBeforeClose(
        for pcId: String,
        request: ScreenWriteRequest,
        acceptLanguage: String?
    ) -> Task<Void, Never>?
    func closeScreenApp(
        _ appId: String,
        on pcId: String,
        force: Bool,
        acceptLanguage: String?
    ) async -> ScreenStateResponse
    func fetchScreenTargets(for pcId: String) async -> ScreenTargetsResponse
    func startScreenTargetsPolling(
        for pcId: String,
        intervalNs: UInt64,
        onUpdate: @escaping @MainActor (ScreenTargetsResponse) -> Void
    ) -> Task<Void, Never>
    func fetchScreenLibrary(
        for pcId: String,
        ifNoneMatch: String?,
        acceptLanguage: String?
    ) async -> ScreenLibraryResponse
    func fetchScreenAppArt(
        for pcId: String,
        appId: String,
        kind: AppArtKind,
        ifNoneMatch: String?
    ) async -> AppArtworkFetchResult

    func fetchScreenStreams(for pcId: String) async -> ScreenStreamsRosterResponseDto
    func fetchScreenDisplays(for pcId: String) async -> ScreenDisplaysResponseDto
    func createScreenStream(
        for pcId: String,
        request: CreateStreamRequestDto,
        acceptLanguage: String?
    ) async -> MultiStreamActionResponseDto
    func patchScreenStream(
        for pcId: String,
        streamId: String,
        request: PatchStreamRequestDto,
        acceptLanguage: String?
    ) async -> MultiStreamActionResponseDto
    func deleteScreenStream(
        for pcId: String,
        streamId: String,
        stopApp: Bool,
        acceptLanguage: String?
    ) async -> MultiStreamActionResponseDto
    func updateStreamInputPolicy(
        for pcId: String,
        streamId: String,
        policy: StreamInputPolicyDto
    ) async -> MultiStreamActionResponseDto
    func setRosterPanicMute(for pcId: String, muted: Bool) async -> MultiStreamActionResponseDto
    func sendScreenStreamDeleteBeforeClose(for pcId: String, streamId: String, acceptLanguage: String?)
    func setCastOverlayMode(_ mode: CastOverlayMode, on pcId: String) async -> Bool
}

package extension ScreenRestGateway {
    func fetchScreen(for pcId: String) async -> ScreenStateResponse {
        await fetchScreen(for: pcId, acceptLanguage: nil)
    }

    func writeScreen(for pcId: String, request: ScreenWriteRequest) async -> ScreenStateResponse {
        await writeScreen(for: pcId, request: request, acceptLanguage: nil)
    }

    func closeScreenApp(_ appId: String, on pcId: String, force: Bool = false) async -> ScreenStateResponse {
        await closeScreenApp(appId, on: pcId, force: force, acceptLanguage: nil)
    }

    func startScreenTargetsPolling(
        for pcId: String,
        onUpdate: @escaping @MainActor (ScreenTargetsResponse) -> Void
    ) -> Task<Void, Never> {
        startScreenTargetsPolling(for: pcId, intervalNs: 2_000_000_000, onUpdate: onUpdate)
    }
}
