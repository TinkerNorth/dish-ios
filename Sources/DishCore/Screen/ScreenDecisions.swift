// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Wire-parsed values for `video.on`, `audio.on`, `audio.route`, `ended.what`
/// and `hostFeatures.screen` denials (`dish-design/docs/states/play-states.md`).
package enum ScreenVideoPlacement: Equatable, Sendable {
    case none
    case selfDevice
    case otherDevice
    case cast(target: String, name: String, sentBySelf: Bool)

    package static func parse(on raw: String?, target: String?, name: String?, sentBy: String?) -> ScreenVideoPlacement {
        switch raw {
        case "self": .selfDevice
        case "other": .otherDevice
        case "cast":
            if let target, !target.isEmpty, let name, !name.isEmpty {
                .cast(target: target, name: name, sentBySelf: sentBy == "self")
            } else {
                .none
            }
        default: .none
        }
    }
}

package enum ScreenAudioLocation: Equatable, Sendable {
    case none
    case selfDevice
    case otherDevice
    case cast

    package static func parse(_ raw: String?) -> ScreenAudioLocation {
        switch raw {
        case "self": .selfDevice
        case "other": .otherDevice
        case "cast": .cast
        default: .none
        }
    }
}

package enum ScreenAudioRoute: Equatable, Sendable {
    case picture
    case device
    case off

    package static func parse(_ raw: String?) -> ScreenAudioRoute? {
        switch raw {
        case "picture": .picture
        case "device": .device
        case "none": .off
        default: nil
        }
    }
}

package enum ScreenEndedKind: Equatable, Sendable {
    case picture
    case sound

    package static func parse(_ raw: String?) -> ScreenEndedKind? {
        switch raw {
        case "picture": .picture
        case "sound": .sound
        default: nil
        }
    }
}

/// Why a PC's screen is allowed or unavailable (`play-states.md` "From the wire to the words").
package enum ScreenAccessDecision: Equatable, Sendable {
    case allowed
    case olderSatellite
    case notSupported
    case disabledByHost
    case notAvailable

    package static func resolve(
        screenCapabilityPresent: Bool,
        screenSupported: Bool,
        granted: Bool,
        denyReason: String?
    ) -> ScreenAccessDecision {
        if !screenCapabilityPresent {
            return .olderSatellite
        }
        if !screenSupported {
            return .notSupported
        }
        if granted {
            return .allowed
        }
        switch denyReason {
        case ProtocolConstants.hostDenyNotSupported: return .notSupported
        case ProtocolConstants.hostDenyDisabledByHost: return .disabledByHost
        default: return .notAvailable
        }
    }
}

/// Picture ending displayed on the play card and PC page when `video.on == none`.
package enum PictureEndingDecision: Equatable, Sendable {
    case appClosed
    case couldntStart
    case couldntShowScreen
    case connectionLost
    case stopped
}

/// Sound-alone ending toast (tier 4, never shown on the play card).
package enum SoundEndingDecision: Equatable, Sendable {
    case anotherDeviceTookSound
    case couldntPlaySound
    case soundConnectionLost
    case soundStopped
}

/// Sparse delta write for `POST /api/screen` (`play-states.md` "From an act to the wire").
/// Nil fields are omitted from JSON so stale client reads never overwrite host state.
package struct ScreenWriteIntent: Equatable, Sendable {
    package let app: String?
    package let video: String?
    package let audio: String?

    package init(app: String? = nil, video: String? = nil, audio: String? = nil) {
        self.app = app
        self.video = video
        self.audio = audio
    }

    package var needsViewer: Bool {
        video == "self" || audio == "self"
    }

    package var isEmpty: Bool {
        app == nil && video == nil && audio == nil
    }
}

/// Every user or system act that writes `POST /api/screen`.
package enum ScreenAct: Equatable, Sendable {
    case playTile(appId: String)
    case showHere
    case showOnCast(targetId: String)
    case stopPicture
    case leavePlaySurface
    case pictureUnplayable
    case soundHereOn
    case soundHereOff
    case soundWithScreen
    case soundOff
    case systemStoppedSound
    case anotherPcTookDevice
    case cleanStaleViewer(videoSelf: Bool, soundAloneSelf: Bool)
}

/// Pure wire-to-words and act-to-wire mappings matching `dish-design/docs/states/play-states.md`.
package enum ScreenDecisions {
    package static let desktopAppId = "desktop"

    /// Maps a `ScreenEndReason` for `what == "picture"` to the play card's ending status,
    /// or nil when the reason produces no card ending of its own (`takenOver`, `shutdown`, `restarted`).
    package static func pictureEnding(for reason: ScreenEndReason) -> PictureEndingDecision? {
        switch reason {
        case .appExited, .closed: .appClosed
        case .launchFailed: .couldntStart
        case .captureFailed, .encoderFailed, .viewerFailed: .couldntShowScreen
        case .viewerLost, .sessionClosed: .connectionLost
        case .stopped, .disabledByHost, .adminStopped: .stopped
        case .takenOver, .shutdown, .restarted: nil
        }
    }

    /// Maps a `ScreenEndReason` for `what == "sound"` to its tier-4 toast message.
    package static func soundEnding(for reason: ScreenEndReason) -> SoundEndingDecision {
        switch reason {
        case .takenOver: .anotherDeviceTookSound
        case .captureFailed, .encoderFailed, .viewerFailed: .couldntPlaySound
        case .viewerLost, .sessionClosed: .soundConnectionLost
        case .appExited, .launchFailed, .closed, .stopped, .disabledByHost, .shutdown, .restarted, .adminStopped: .soundStopped
        }
    }

    /// Exact row-by-row mapping from `play-states.md` "From an act to the wire".
    package static func writeIntent(
        for act: ScreenAct,
        video: ScreenVideoPlacement,
        audioRoute: ScreenAudioRoute?,
        hasCurrentApp: Bool
    ) -> ScreenWriteIntent {
        let videoIsNowhere = video == .none
        let unmuteWhenComingHere: String? = audioRoute == .off ? "picture" : nil
        switch act {
        case let .playTile(appId):
            let nextVideo: String? = videoIsNowhere ? "self" : nil
            let nextAudio: String? = videoIsNowhere ? unmuteWhenComingHere : nil
            return ScreenWriteIntent(app: appId, video: nextVideo, audio: nextAudio)
        case .showHere:
            return ScreenWriteIntent(
                app: hasCurrentApp ? nil : desktopAppId,
                video: "self",
                audio: unmuteWhenComingHere
            )
        case let .showOnCast(targetId):
            return ScreenWriteIntent(
                app: hasCurrentApp ? nil : desktopAppId,
                video: targetId,
                audio: nil
            )
        case .stopPicture, .leavePlaySurface, .pictureUnplayable:
            return ScreenWriteIntent(video: "none")
        case .soundHereOn:
            return ScreenWriteIntent(
                app: hasCurrentApp ? nil : desktopAppId,
                audio: "self"
            )
        case .soundHereOff, .soundWithScreen:
            return ScreenWriteIntent(audio: "picture")
        case .soundOff, .systemStoppedSound, .anotherPcTookDevice:
            return ScreenWriteIntent(audio: "none")
        case let .cleanStaleViewer(videoSelf, soundAloneSelf):
            return ScreenWriteIntent(
                video: videoSelf ? "none" : nil,
                audio: soundAloneSelf ? "none" : nil
            )
        }
    }
}
