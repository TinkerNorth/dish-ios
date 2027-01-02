// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Narrow repository seam for remembered screen grants and app lists (`ScreenGrantStore`).
@MainActor
package protocol ScreenGrantRepository: AnyObject {
    func showsPlayCard(for pcId: String) -> Bool
    func rememberedApps(for pcId: String) -> [RememberedScreenApp]
    func recordGrant(_ granted: Bool, for pcId: String)
    func recordApps(_ apps: [ScreenAppDto], for pcId: String)
}

extension ScreenGrantStore: ScreenGrantRepository {}

/// Injectable probe for active audio output device channel count and name
/// so audio-route tests never depend on live AVAudioSession hardware.
package protocol AudioOutputInfoProviding: Sendable {
    func maxOutputChannels() -> Int
    func outputDeviceName() -> String
}

package struct SystemAudioOutputInfoProvider: AudioOutputInfoProviding, Sendable {
    package init() {}

    package func maxOutputChannels() -> Int {
        ScreenHardwareCaps.maxAudioOutputChannels()
    }

    package func outputDeviceName() -> String {
        ScreenHardwareCaps.currentAudioOutputDeviceName()
    }
}

/// Inert default audio output probe for headless tests and previews.
package struct InertAudioOutputInfoProvider: AudioOutputInfoProviding, Sendable {
    package init() {}

    package func maxOutputChannels() -> Int {
        2
    }

    package func outputDeviceName() -> String {
        ""
    }
}

/// Injectable probe for local VideoToolbox / hardware decode capabilities.
package protocol HardwareCapabilitiesProviding: Sendable {
    func supportsHardwareAv1() -> Bool
    func supportsHardwareChroma444() -> Bool
    func supportedVideoCodecs() -> [String]
}

package struct SystemHardwareCapabilitiesProvider: HardwareCapabilitiesProviding, Sendable {
    package init() {}

    package func supportsHardwareAv1() -> Bool {
        ScreenHardwareCaps.supportsHardwareAv1()
    }

    package func supportsHardwareChroma444() -> Bool {
        ScreenHardwareCaps.supportsHardwareChroma444(for: .hevc)
    }

    package func supportedVideoCodecs() -> [String] {
        ScreenHardwareCaps.supportedVideoCodecs()
    }
}

/// Inert default hardware capability probe for headless tests and previews.
package struct InertHardwareCapabilitiesProvider: HardwareCapabilitiesProviding, Sendable {
    package init() {}

    package func supportsHardwareAv1() -> Bool {
        false
    }

    package func supportsHardwareChroma444() -> Bool {
        false
    }

    package func supportedVideoCodecs() -> [String] {
        ["h264", "hevc"]
    }
}

/// Constructor-injected host bridge replacing all mutable post-init closures on
/// `ScreenSessionManager` (`isSceneActive`, `currentLinkKind`, `quickSettingsForPc`,
/// `resolvedSettingsForStream`, `autoBindUnboundControllers`, `onPictureSessionEnded`,
/// `onOverlayReset`).
@MainActor
package protocol ScreenHostBridge: AnyObject {
    var isSceneActive: Bool { get }
    var currentLinkKind: ViewerLinkKind { get }
    func resolvedSettings(for pcId: String, appId: String?) -> StreamQuickSettings
    func autoBindUnboundControllers(to pcId: String) -> [String]
    func pictureSessionEnded(for pcId: String)
    func resetPlayOverlay()
}

/// Inert default bridge for standalone unit tests of `ScreenSessionManager`.
@MainActor
package final class InertScreenHostBridge: ScreenHostBridge {
    package var isSceneActive = true
    package var currentLinkKind: ViewerLinkKind = .wifi
    package var quickSettings: StreamQuickSettings = .defaults
    package var autoBoundSlotIds: [String] = []
    package private(set) var endedPicturePcIds: [String] = []
    package private(set) var overlayResetCount = 0

    package init() {}

    package func resolvedSettings(for _: String, appId _: String?) -> StreamQuickSettings {
        quickSettings
    }

    package func autoBindUnboundControllers(to _: String) -> [String] {
        autoBoundSlotIds
    }

    package func pictureSessionEnded(for pcId: String) {
        endedPicturePcIds.append(pcId)
    }

    package func resetPlayOverlay() {
        overlayResetCount += 1
    }
}

/// Exhaustive async executor for `[ScreenSessionEffect]` emitted by `reduceScreenSession`.
@MainActor
package protocol ScreenEffectExecuting: AnyObject {
    @discardableResult
    func openMediaLane(offer: ScreenStreamOfferInfo, for pcId: String) -> Bool
    func openPlaySurface(for pcId: String)
    func closePlaySurface(for pcId: String)
    func autoBindControllers(for pcId: String)
    func teardownMediaLane(for pcId: String)
    func deleteV8Stream(streamId: String, stopApp: Bool, for pcId: String) async
    func patchV8StreamToSoundAlone(streamId: String, for pcId: String) async
    func postLegacyStopVideo(keepSoundAlone: Bool, for pcId: String) async
    func stopMoonlightStream(for pcId: String)
    func revokeScreenGrant(for pcId: String)
    func surfaceConflict(_ notice: MultiStreamConflictNotice, for pcId: String)
    func surfaceAdminStopped(for pcId: String)
}

/// Synchronous executor for non-async lifecycle transitions (backgrounding,
/// connection drops, grant revocation, media stream ended).
@MainActor
package protocol ScreenSyncEffectExecuting: AnyObject {
    @discardableResult
    func openMediaLane(offer: ScreenStreamOfferInfo, for pcId: String) -> Bool
    func openPlaySurface(for pcId: String)
    func closePlaySurface(for pcId: String)
    func autoBindControllers(for pcId: String)
    func teardownMediaLane(for pcId: String)
    func queueBackgroundDeleteV8Stream(streamId: String, stopApp: Bool, for pcId: String)
    func queueBackgroundLegacyStopVideo(keepSoundAlone: Bool, for pcId: String)
    func stopMoonlightStream(for pcId: String)
    func revokeScreenGrant(for pcId: String)
    func surfaceConflict(_ notice: MultiStreamConflictNotice, for pcId: String)
    func surfaceAdminStopped(for pcId: String)
}
