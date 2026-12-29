// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Owns local sound-session routing, Lock Screen / Control Center Now Playing
/// integration, sound-alone background survival, and output device channel
/// probing (`AudioOutputInfoProviding`).
@MainActor
@Observable
package final class ScreenAudioRouteController {
    package private(set) var activeSoundPcId: String?
    package private(set) var nowPlayingPausedPcId: String?

    @ObservationIgnored private let restGateway: any ScreenRestGateway
    @ObservationIgnored private let nowPlaying: any NowPlayingControlling
    @ObservationIgnored private let audioOutput: any AudioOutputInfoProviding
    @ObservationIgnored private var nowPlayingTitle = "PC sound"
    @ObservationIgnored private var pendingSoundResumePcId: String?
    @ObservationIgnored private var lastPausedSoundPcId: String?

    package init(
        restGateway: any ScreenRestGateway,
        nowPlaying: any NowPlayingControlling,
        audioOutput: any AudioOutputInfoProviding = SystemAudioOutputInfoProvider()
    ) {
        self.restGateway = restGateway
        self.nowPlaying = nowPlaying
        self.audioOutput = audioOutput
    }

    package var maxOutputChannels: Int {
        audioOutput.maxOutputChannels()
    }

    package var outputDeviceName: String {
        audioOutput.outputDeviceName()
    }

    package var lastPausedPcId: String? {
        lastPausedSoundPcId
    }

    package func wireNowPlaying(
        onResume: @escaping @MainActor (String) async -> Void,
        onPause: @escaping @MainActor (String) async -> Void
    ) {
        nowPlaying.setHandlers(
            onPlay: { [weak self] in
                guard let self, let pcId = nowPlayingPausedPcId ?? activeSoundPcId ?? lastPausedSoundPcId else { return }
                nowPlayingPausedPcId = nil
                lastPausedSoundPcId = nil
                Task { await onResume(pcId) }
            },
            onPause: { [weak self] in
                guard let self, let pcId = activeSoundPcId else { return }
                nowPlayingPausedPcId = pcId
                lastPausedSoundPcId = pcId
                nowPlaying.update(title: nowPlayingTitle, playing: false)
                Task { await onPause(pcId) }
            }
        )
    }

    package func updateTitle(_ title: String) {
        nowPlayingTitle = title
        syncNowPlaying()
    }

    package func syncNowPlaying() {
        if let activePc = activeSoundPcId, restGateway.linkInfo(for: activePc).hasLiveSession {
            nowPlaying.update(title: nowPlayingTitle, playing: true)
        } else if let pausedPc = nowPlayingPausedPcId {
            let link = restGateway.linkInfo(for: pausedPc)
            if link.hasLiveSession, link.screenGranted {
                nowPlaying.update(title: nowPlayingTitle, playing: false)
            } else {
                nowPlayingPausedPcId = nil
                nowPlaying.clear()
            }
        } else {
            nowPlayingPausedPcId = nil
            nowPlaying.clear()
        }
    }

    package func setActiveSound(_ pcId: String?) {
        activeSoundPcId = pcId
        if let pcId, nowPlayingPausedPcId == pcId {
            nowPlayingPausedPcId = nil
        }
    }

    package func clearActiveSoundIfMatching(_ pcId: String) {
        if activeSoundPcId == pcId {
            activeSoundPcId = nil
        }
    }

    package func updateFromServerState(pcId: String, audioHere: Bool, preserveV8: Bool) {
        if audioHere {
            setActiveSound(pcId)
        } else if activeSoundPcId == pcId, !preserveV8 {
            activeSoundPcId = nil
        }
    }

    package func markSystemPause(pcId: String, keepNowPlayingPaused: Bool) {
        if keepNowPlayingPaused {
            nowPlayingPausedPcId = pcId
        } else if nowPlayingPausedPcId == pcId {
            nowPlayingPausedPcId = nil
        }
    }

    package func setPendingResume(for pcId: String?) {
        pendingSoundResumePcId = pcId
    }

    package func takePendingResume(matching pcId: String) -> Bool {
        guard pendingSoundResumePcId == pcId else { return false }
        pendingSoundResumePcId = nil
        return true
    }

    package func clearPausedMarkers(for pcId: String) {
        if nowPlayingPausedPcId == pcId {
            nowPlayingPausedPcId = nil
        }
        if lastPausedSoundPcId == pcId {
            lastPausedSoundPcId = nil
        }
        if pendingSoundResumePcId == pcId {
            pendingSoundResumePcId = nil
        }
    }

    package func clearForPc(_ pcId: String, clearPendingAndLast: Bool) {
        clearActiveSoundIfMatching(pcId)
        if nowPlayingPausedPcId == pcId {
            nowPlayingPausedPcId = nil
        }
        if clearPendingAndLast {
            if lastPausedSoundPcId == pcId {
                lastPausedSoundPcId = nil
            }
            if pendingSoundResumePcId == pcId {
                pendingSoundResumePcId = nil
            }
        }
        syncNowPlaying()
    }

    package func clearNowPlayingForBackground() {
        nowPlayingPausedPcId = nil
        nowPlaying.clear()
    }

    package func isHoldingSoundAlone(on pcId: String, state: ScreenStateResponse?) -> Bool {
        guard let state else { return false }
        return state.audio.location == .selfDevice && state.video.placement != .selfDevice
    }

    package func backgroundKeptConnectionIds(stateFor: (String) -> ScreenStateResponse?) -> Set<String> {
        if let soundPcId = activeSoundPcId, isHoldingSoundAlone(on: soundPcId, state: stateFor(soundPcId)) {
            return [soundPcId]
        }
        return []
    }
}
