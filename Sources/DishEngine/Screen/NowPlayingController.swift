// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import MediaPlayer

/// Abstraction over iOS Lock Screen / Control Center Now Playing controls so
/// `AppContainer` and unit tests can drive D-91 audio controls cleanly.
@MainActor
package protocol NowPlayingControlling: AnyObject {
    func update(title: String, playing: Bool)
    func setHandlers(onPlay: @escaping @MainActor () -> Void, onPause: @escaping @MainActor () -> Void)
    func clear()
}

/// Inert no-op implementation used by default in tests, headless models, and tvOS
/// (where Apple TV never runs background audio alone and Siri Remote Play/Pause
/// follows D-96 overlay rules).
@MainActor
package final class InertNowPlayingController: NowPlayingControlling {
    package init() {}
    package func update(title _: String, playing _: Bool) {}
    package func setHandlers(onPlay _: @escaping @MainActor () -> Void, onPause _: @escaping @MainActor () -> Void) {}
    package func clear() {}
}

/// Platform default Now Playing controller (`InertNowPlayingController` on tvOS,
/// `SystemNowPlayingController` on iOS/iPadOS).
@MainActor
package func defaultNowPlayingController() -> any NowPlayingControlling {
    #if os(tvOS)
    InertNowPlayingController()
    #else
    SystemNowPlayingController()
    #endif
}

/// Live `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter` controller for D-91
/// PC sound playback.
///
/// Privacy & D-91 rules:
/// - Title is ONLY the localized generic label `"PC sound"` — NEVER the PC name
///   and NEVER the app name.
/// - `isLiveStream = true` with no duration, no elapsed time, no scrub/skip.
/// - Pause sends `POST /api/screen {"audio":"none"}` and keeps the control
///   paused while the PC remains connected so Play can resume live (`"self"`).
@MainActor
package final class SystemNowPlayingController: NowPlayingControlling {

    private var onPlay: (@MainActor () -> Void)?
    private var onPause: (@MainActor () -> Void)?
    private var playTarget: Any?
    private var pauseTarget: Any?
    private var toggleTarget: Any?
    private var isPlaying = false
    private var isActive = false

    package init() {}

    package func setHandlers(
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void
    ) {
        self.onPlay = onPlay
        self.onPause = onPause
    }

    package func update(title: String, playing: Bool) {
        isPlaying = playing
        if !isActive {
            attachCommands()
            isActive = true
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0
        ]
        center.playbackState = playing ? .playing : .paused
    }

    package func clear() {
        isActive = false
        isPlaying = false
        detachCommands()
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    private func attachCommands() {
        let commands = MPRemoteCommandCenter.shared()
        disableUnusedCommands(commands)

        commands.playCommand.isEnabled = true
        commands.pauseCommand.isEnabled = true
        commands.togglePlayPauseCommand.isEnabled = true

        playTarget = commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onPlay?() }
            return .success
        }
        pauseTarget = commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onPause?() }
            return .success
        }
        toggleTarget = commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if isPlaying {
                    onPause?()
                } else {
                    onPlay?()
                }
            }
            return .success
        }
    }

    private func detachCommands() {
        let commands = MPRemoteCommandCenter.shared()
        if let playTarget {
            commands.playCommand.removeTarget(playTarget)
            self.playTarget = nil
        }
        if let pauseTarget {
            commands.pauseCommand.removeTarget(pauseTarget)
            self.pauseTarget = nil
        }
        if let toggleTarget {
            commands.togglePlayPauseCommand.removeTarget(toggleTarget)
            self.toggleTarget = nil
        }
        commands.playCommand.isEnabled = false
        commands.pauseCommand.isEnabled = false
        commands.togglePlayPauseCommand.isEnabled = false
    }

    private func disableUnusedCommands(_ commands: MPRemoteCommandCenter) {
        commands.nextTrackCommand.isEnabled = false
        commands.previousTrackCommand.isEnabled = false
        commands.seekForwardCommand.isEnabled = false
        commands.seekBackwardCommand.isEnabled = false
        commands.changePlaybackPositionCommand.isEnabled = false
        commands.skipForwardCommand.isEnabled = false
        commands.skipBackwardCommand.isEnabled = false
    }
}
