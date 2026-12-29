// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Handles D-103 live mid-stream reconfiguration (Protocol 7 `POST /api/screen`
/// and Protocol 8 `PATCH /api/screen/streams/{id}` with `fastPath == 3` media
/// credential rotation) and D-104 conditional ETag library refreshes.
@MainActor
package final class StreamSettingsReconfigurator {
    private let restGateway: any ScreenRestGateway
    private let hardwareCaps: any HardwareCapabilitiesProviding
    private var libraryEtags: [String: String] = [:]

    package init(
        restGateway: any ScreenRestGateway,
        hardwareCaps: any HardwareCapabilitiesProviding = SystemHardwareCapabilitiesProvider()
    ) {
        self.restGateway = restGateway
        self.hardwareCaps = hardwareCaps
    }

    package var supportedVideoCodecs: [String] {
        hardwareCaps.supportedVideoCodecs()
    }

    package struct ReconfigureContext {
        package let state: ScreenStateResponse?
        package let v8StreamId: String?
        package let legacyStreamId: UInt32?
        package let hasMediaClient: Bool
        package let displayMetrics: ScreenDisplayMetrics
        package let acceptLanguage: String?
    }

    package enum LiveReconfigureOutcome {
        case ignored
        case v7Success(ScreenStateResponse)
        case v8Rotated(streamId: String, stream: ScreenStreamDto, channels: Int?)
        case v8ChannelSwitch(channels: Int)
        case v8SuccessNoMediaChange
        case failed(ScreenStateResponse)
    }

    package func applyLiveQuickSettings(
        _ resolved: StreamQuickSettings,
        fastPath: StreamReconfigureFastPath,
        on pcId: String,
        context: ReconfigureContext
    ) async -> LiveReconfigureOutcome {
        guard fastPath != .none else { return .ignored }
        let isLocalActive = (context.state?.video.placement == .selfDevice)
            || (context.state?.audio.location == .selfDevice)
            || (context.v8StreamId != nil && context.hasMediaClient)
        guard isLocalActive else { return .ignored }
        if restGateway.speaksProtocol8(for: pcId), let v8Id = context.v8StreamId {
            return await applyV8(resolved, streamId: v8Id, on: pcId, context: context)
        }
        let keepDeviceAudio = context.state?.audio.location == .selfDevice && context.state?.audio.parsedRoute == .device
        let request = ScreenWriteRequest(
            video: context.state?.video.placement == .selfDevice ? "self" : nil,
            audio: keepDeviceAudio ? "self" : nil,
            keep: context.legacyStreamId,
            viewer: nil,
            sessionMode: resolved.sessionMode,
            quickSettings: resolved,
            displayWidth: context.displayMetrics.widthPx,
            displayHeight: context.displayMetrics.heightPx,
            includeAutoResets: true
        )
        let response = await restGateway.writeScreen(for: pcId, request: request, acceptLanguage: context.acceptLanguage)
        return response.httpStatus == 200 ? .v7Success(response) : .failed(response)
    }

    private func applyV8(
        _ resolved: StreamQuickSettings,
        streamId: String,
        on pcId: String,
        context: ReconfigureContext
    ) async -> LiveReconfigureOutcome {
        let wireQuick = ScreenQuickSettingsWireDto(
            resolved: resolved,
            displayWidth: context.displayMetrics.widthPx,
            displayHeight: context.displayMetrics.heightPx,
            includeAutoResets: true
        )
        let request = PatchStreamRequestDto(
            sessionMode: resolved.sessionMode.rawValue,
            quickSettings: wireQuick
        )
        let ack = await restGateway.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: request,
            acceptLanguage: context.acceptLanguage
        )
        guard ack.isSuccess else {
            var err = ScreenStateResponse()
            err.httpStatus = ack.httpStatus
            err.reachable = ack.reachable
            err.error = ack.error
            err.code = ack.code
            return .failed(err)
        }
        let channels = ack.audioChannels ?? ack.streamEntry?.audioChannels
        if ack.fastPath == 3, let rotated = ack.toScreenStreamDto() {
            return .v8Rotated(streamId: ack.streamId ?? String(rotated.id), stream: rotated, channels: channels)
        }
        if let channels, channels > 0 {
            return .v8ChannelSwitch(channels: channels)
        }
        return .v8SuccessNoMediaChange
    }

    package func refreshLibrary(
        for pcId: String,
        force: Bool,
        acceptLanguage: String?
    ) async -> ScreenLibraryResponse {
        let etag = force ? nil : libraryEtags[pcId]
        let response = await restGateway.fetchScreenLibrary(for: pcId, ifNoneMatch: etag, acceptLanguage: acceptLanguage)
        if !response.notModified, response.httpStatus == 200, let freshTag = response.etag {
            libraryEtags[pcId] = freshTag
        }
        return response
    }
}
