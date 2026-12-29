// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
@testable import DishEngine

/// Deterministic in-memory `ScreenRestGateway` double for `< 1 ms` unit tests
/// of `ScreenSessionManager` and all Screen collaborators (zero sockets/TLS).
@MainActor
final class FakeScreenRestGateway: ScreenRestGateway {
    var linkInfoByPc: [String: ScreenHostLinkInfo] = [:]
    var v8ByPc: [String: Bool] = [:]
    var connectedGrantedIds: [String] = []
    var fetchScreenResponse: ScreenStateResponse = {
        var r = ScreenStateResponse()
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var writeScreenResponse: ScreenStateResponse = {
        var r = ScreenStateResponse()
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var closeAppResponse: ScreenStateResponse = {
        var r = ScreenStateResponse()
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var libraryResponse: ScreenLibraryResponse = {
        var r = ScreenLibraryResponse()
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var targetsResponse: ScreenTargetsResponse = {
        var r = ScreenTargetsResponse()
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var displaysResponse: ScreenDisplaysResponseDto = {
        var r = ScreenDisplaysResponseDto()
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var streamsResponse: ScreenStreamsRosterResponseDto = {
        var r = ScreenStreamsRosterResponseDto()
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var createStreamAck: MultiStreamActionResponseDto = {
        var r = MultiStreamActionResponseDto()
        r.ok = true
        r.httpStatus = 201
        r.reachable = true
        return r
    }()

    var patchStreamAck: MultiStreamActionResponseDto = {
        var r = MultiStreamActionResponseDto()
        r.ok = true
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var deleteStreamAck: MultiStreamActionResponseDto = {
        var r = MultiStreamActionResponseDto()
        r.ok = true
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var inputPolicyAck: MultiStreamActionResponseDto = {
        var r = MultiStreamActionResponseDto()
        r.ok = true
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var panicMuteAck: MultiStreamActionResponseDto = {
        var r = MultiStreamActionResponseDto()
        r.ok = true
        r.httpStatus = 200
        r.reachable = true
        return r
    }()

    var castOverlayResult = true

    private(set) var writeRequests: [(pcId: String, request: ScreenWriteRequest)] = []
    private(set) var closeRequests: [(pcId: String, appId: String, force: Bool)] = []
    private(set) var libraryRequests: [(pcId: String, etag: String?)] = []
    private(set) var createRequests: [(pcId: String, request: CreateStreamRequestDto)] = []
    private(set) var patchRequests: [(pcId: String, streamId: String, request: PatchStreamRequestDto)] = []
    private(set) var deleteRequests: [(pcId: String, streamId: String, stopApp: Bool)] = []
    private(set) var backgroundStopCount = 0
    private(set) var backgroundDeleteIds: [String] = []
    private(set) var connectRequestedIds: [String] = []
    private(set) var revokedPcIds: [String] = []
    private(set) var castOverlayWrites: [(pcId: String, mode: CastOverlayMode)] = []
    var pairingKeyByPc: [String: Data] = [:]

    func linkInfo(for pcId: String) -> ScreenHostLinkInfo {
        linkInfoByPc[pcId] ?? ScreenHostLinkInfo(hasLiveSession: true, screenGranted: true, pcName: "Test PC")
    }

    func speaksProtocol8(for pcId: String) -> Bool {
        v8ByPc[pcId] ?? false
    }

    func pairingKeyData(for pcId: String) -> Data? {
        pairingKeyByPc[pcId]
    }

    func connectedGrantedPcIds() -> [String] {
        connectedGrantedIds
    }

    func requestConnectIfKnown(pcId: String) {
        connectRequestedIds.append(pcId)
    }

    func markScreenRevoked(for pcId: String) {
        revokedPcIds.append(pcId)
    }

    func fetchScreen(for _: String, acceptLanguage _: String?) async -> ScreenStateResponse {
        fetchScreenResponse
    }

    func writeScreen(for pcId: String, request: ScreenWriteRequest, acceptLanguage _: String?) async -> ScreenStateResponse {
        writeRequests.append((pcId, request))
        return writeScreenResponse
    }

    func closeScreenApp(_ appId: String, on pcId: String, force: Bool, acceptLanguage _: String?) async -> ScreenStateResponse {
        closeRequests.append((pcId, appId, force))
        return closeAppResponse
    }

    func fetchScreenLibrary(for pcId: String, ifNoneMatch: String?, acceptLanguage _: String?) async -> ScreenLibraryResponse {
        libraryRequests.append((pcId, ifNoneMatch))
        return libraryResponse
    }

    func fetchScreenTargets(for _: String) async -> ScreenTargetsResponse {
        targetsResponse
    }

    func setCastOverlayMode(_ mode: CastOverlayMode, on pcId: String) async -> Bool {
        castOverlayWrites.append((pcId, mode))
        return castOverlayResult
    }

    func fetchScreenAppArt(
        for _: String,
        appId _: String,
        kind _: AppArtKind,
        ifNoneMatch _: String?
    ) async -> AppArtworkFetchResult {
        AppArtworkFetchResult(data: nil, etag: nil, notModified: false, variant: nil, aspect: nil)
    }

    func startScreenTargetsPolling(
        for _: String,
        intervalNs _: UInt64,
        onUpdate: @escaping @MainActor (ScreenTargetsResponse) -> Void
    ) -> Task<Void, Never> {
        let reply = targetsResponse
        return Task { @MainActor in onUpdate(reply) }
    }

    @discardableResult
    func sendScreenStopBeforeClose(
        for _: String,
        request _: ScreenWriteRequest,
        acceptLanguage _: String?
    ) -> Task<Void, Never>? {
        backgroundStopCount += 1
        return nil
    }

    func fetchScreenDisplays(for _: String) async -> ScreenDisplaysResponseDto {
        displaysResponse
    }

    func fetchScreenStreams(for _: String) async -> ScreenStreamsRosterResponseDto {
        streamsResponse
    }

    func createScreenStream(
        for pcId: String,
        request: CreateStreamRequestDto,
        acceptLanguage _: String?
    ) async -> MultiStreamActionResponseDto {
        createRequests.append((pcId, request))
        return createStreamAck
    }

    func patchScreenStream(
        for pcId: String,
        streamId: String,
        request: PatchStreamRequestDto,
        acceptLanguage _: String?
    ) async -> MultiStreamActionResponseDto {
        patchRequests.append((pcId, streamId, request))
        return patchStreamAck
    }

    func deleteScreenStream(
        for pcId: String,
        streamId: String,
        stopApp: Bool,
        acceptLanguage _: String?
    ) async -> MultiStreamActionResponseDto {
        deleteRequests.append((pcId, streamId, stopApp))
        return deleteStreamAck
    }

    func updateStreamInputPolicy(for _: String, streamId _: String, policy _: StreamInputPolicyDto) async -> MultiStreamActionResponseDto {
        inputPolicyAck
    }

    func setRosterPanicMute(for _: String, muted _: Bool) async -> MultiStreamActionResponseDto {
        panicMuteAck
    }

    func sendScreenStreamDeleteBeforeClose(for _: String, streamId: String, acceptLanguage _: String?) {
        backgroundDeleteIds.append(streamId)
    }
}

/// Spy executor capturing every executed `ScreenSessionEffect` in exact order.
@MainActor
final class SpyScreenEffectExecutor: ScreenEffectExecuting, ScreenSyncEffectExecuting {
    private(set) var events: [String] = []
    var openMediaLaneResult = true

    @discardableResult
    func openMediaLane(offer: ScreenStreamOfferInfo, for pcId: String) -> Bool {
        events.append("openMedia:\(pcId):\(offer.streamId)")
        return openMediaLaneResult
    }

    func openPlaySurface(for pcId: String) {
        events.append("openPlay:\(pcId)")
    }

    func closePlaySurface(for pcId: String) {
        events.append("closePlay:\(pcId)")
    }

    func autoBindControllers(for pcId: String) {
        events.append("autoBind:\(pcId)")
    }

    func teardownMediaLane(for pcId: String) {
        events.append("teardown:\(pcId)")
    }

    func deleteV8Stream(streamId: String, stopApp: Bool, for pcId: String) async {
        events.append("deleteV8:\(pcId):\(streamId):\(stopApp)")
    }

    func patchV8StreamToSoundAlone(streamId: String, for pcId: String) async {
        events.append("patchSoundAlone:\(pcId):\(streamId)")
    }

    func postLegacyStopVideo(keepSoundAlone: Bool, for pcId: String) async {
        events.append("legacyStop:\(pcId):\(keepSoundAlone)")
    }

    func queueBackgroundDeleteV8Stream(streamId: String, stopApp: Bool, for pcId: String) {
        events.append("bgDeleteV8:\(pcId):\(streamId):\(stopApp)")
    }

    func queueBackgroundLegacyStopVideo(keepSoundAlone: Bool, for pcId: String) {
        events.append("bgLegacyStop:\(pcId):\(keepSoundAlone)")
    }

    func stopMoonlightStream(for pcId: String) {
        events.append("stopMoonlight:\(pcId)")
    }

    func revokeScreenGrant(for pcId: String) {
        events.append("revokeGrant:\(pcId)")
    }

    func surfaceConflict(_ notice: MultiStreamConflictNotice, for pcId: String) {
        events.append("conflict:\(pcId):\(notice.code)")
    }

    func surfaceAdminStopped(for pcId: String) {
        events.append("adminStopped:\(pcId)")
    }
}
