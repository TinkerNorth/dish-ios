// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// The PC the play screens send to, over every screen: its name and the
/// round trip, beside a dot for how the link is doing.
struct PlayPillState: Equatable {
    let pcName: String
    let detail: String
    let mark: StatusMark
    let detailColor: Color
}

/// What a face button shows: a letter, or a PlayStation glyph.
enum FaceGlyph: Equatable {
    case letter(String)
    case symbol(String)
}

/// A face button, by the button it presses.
struct FaceButtonState: Equatable {
    let button: WireButton
    let glyph: FaceGlyph
    let tint: Color
}

/// One skin choice in the on-screen gamepad skin menu (5 canonical skins, D-73).
struct PadSkinOption: Equatable, Identifiable {
    let skin: PadSkin
    let title: String

    var id: PadSkin {
        skin
    }
}

/// Play-screen link-loss guard overlay after the 5 s disconnect grace expires.
struct PlayLinkLostState: Equatable {
    let title: String
    let body: String
    let reconnectTitle: String
    let leaveTitle: String
}

/// PadArrange editor labels and current per-(skin, orientation) layout + D-108 overlay prefs.
struct PadArrangeState: Equatable {
    let title: String
    let skinTitle: String
    let doneTitle: String
    let resetTitle: String
    let sizeLabel: String
    let showTitle: String
    let hideTitle: String
    let opacityLabel: String
    let overlayOpacity: Double
    let stickModeLabel: String
    let stickFloatingTitle: String
    let stickFixedTitle: String
    let stickBehavior: PadStickBehavior
    let feedbackLabel: String
    let hapticsEnabled: Bool
    let skin: PadSkin
    let skinOptions: [PadSkinOption]
    let orientation: PadArrangeOrientation
    let arrangement: PadSkinArrangement
    let clusterTitles: [PadCluster: String]

    func title(for cluster: PadCluster) -> String {
        clusterTitles[cluster] ?? cluster.rawValue
    }
}

/// C2's labels and skin chrome for the 5 canonical skins (Xbox, Xbox 360,
/// PlayStation, DualSense with lightbar + mic-mute, Switch).
struct GamepadCoverState: Equatable {
    let leftShoulder: String
    let rightShoulder: String
    let leftTrigger: String
    let rightTrigger: String
    let top: FaceButtonState
    let left: FaceButtonState
    let right: FaceButtonState
    let bottom: FaceButtonState
    let leftThumb: String
    let rightThumb: String
    let hasLightbar: Bool
    let hasMicMute: Bool
    let micMuteLabel: String
}

/// C4: its glyph and eyebrow, Left, the Scroll strip, Right, move pad hint,
/// and persistent UIPI pointer-refused ErrorBanner (MSG_POINTER_REFUSED = 0x0017).
struct MouseCoverState: Equatable {
    let symbol: String
    let eyebrow: String
    let left: String
    let scroll: String
    let right: String
    let hint: String
    let pointerRefusedTitle: String?
    let pointerRefusedDetail: String?
}

/// The touchpad: its glyph and eyebrow, a plain surface and its two click zones.
struct TouchpadCoverState: Equatable {
    let symbol: String
    let eyebrow: String
    let click: String
    let hint: String
}

/// Everything a play cover draws, whichever screen is up.
struct PlayCoverState: Equatable {
    let screen: PlayScreen
    /// Ground fill: `DishTheme.pictureGround` behind a live picture, `DishTheme.background` otherwise.
    let ground: Color
    /// Non-nil while this device is showing a PC's picture.
    let picture: PictureCoverState?
    /// Nil while no session is up.
    let pill: PlayPillState?
    /// The way out, named for VoiceOver.
    let back: String
    /// Accessibility hint for Back (`The picture stops here. The app keeps running.` over a picture).
    let backHint: String
    /// The gamepad carries the emulated pad's touchpad.
    let trackpad: Bool
    let gamepad: GamepadCoverState
    let mouse: MouseCoverState
    let mouseLayout: MouseSurfaceLayout
    let touchpad: TouchpadCoverState
    /// How the gamepad stands in the measured play bounds.
    let pad: PadLayout
    /// Per-(skin, orientation) PadArrange state.
    let arrange: PadArrangeState
    /// Link-loss guard overlay after 5 s disconnect grace.
    let linkLostGuard: PlayLinkLostState?
    /// Superimposed translucent opacity (`0.15...0.90`, default `0.40`).
    let overlayOpacity: Double
    let overlayFloatingSticks: Bool
    let overlayHapticsEnabled: Bool
    let hasPhysicalController: Bool
}

/// The SF Symbols the play screens, their rows and the gamepad's centre draw.
enum PlaySymbol {
    static let emulate = "chevron.up.chevron.down"
    static let touchpad = "rectangle.and.hand.point.up.left"
    static let mouse = "computermouse"
    static let view = "rectangle.on.rectangle"
    static let guide = "gamecontroller"
    static let menu = "line.3.horizontal"
    static let scrollUp = "chevron.up"
    static let scrollDown = "chevron.down"
}

/// The whole, for a test or a preview that holds one.
func playCoverState(
    facts: ShellFacts,
    screen: PlayScreen,
    window: WindowFacts,
    playSize: CGSize? = nil,
    words: L10n = .app
) -> PlayCoverState {
    playCoverState(play: facts.play, sessions: facts.sessions, screen: screen, window: window, playSize: playSize, words: words)
}

func playCoverState(
    play: PlayFacts?,
    sessions: [SessionFact],
    lowPower: LowPowerFact = .idle,
    screenPlay: ScreenPlayFacts = ScreenPlayFacts(),
    screen: PlayScreen,
    window: WindowFacts,
    playSize: CGSize? = nil,
    overlayOpacity: Double = OverlayOpacityBounds.defaultOpacity,
    stickBehavior: PadStickBehavior = .floatingTethered,
    hapticsEnabled: Bool = true,
    controlMode: PlayControlMode? = nil,
    hasPhysicalController: Bool = false,
    words: L10n = .app
) -> PlayCoverState {
    playCoverState(
        play: play,
        session: playTargetSession(play: play, sessions: sessions),
        lowPower: lowPower,
        screenPlay: screenPlay,
        screen: screen,
        window: window,
        playSize: playSize,
        overlayOpacity: overlayOpacity,
        stickBehavior: stickBehavior,
        hapticsEnabled: hapticsEnabled,
        controlMode: controlMode,
        hasPhysicalController: hasPhysicalController,
        words: words
    )
}

func playCoverState(
    play: PlayFacts?,
    session: SessionFact?,
    lowPower: LowPowerFact = .idle,
    screenPlay: ScreenPlayFacts = ScreenPlayFacts(),
    screen: PlayScreen,
    window: WindowFacts,
    playSize: CGSize? = nil,
    hasPicture: Bool = false,
    overlayOpacity: Double = OverlayOpacityBounds.defaultOpacity,
    stickBehavior: PadStickBehavior = .floatingTethered,
    hapticsEnabled: Bool = true,
    controlMode: PlayControlMode? = nil,
    hasPhysicalController: Bool = false,
    words: L10n = .app
) -> PlayCoverState {
    let padSetup = resolvePlayPadSetup(play: play, window: window, playSize: playSize, words: words)
    let resolvedControlMode = controlMode ?? defaultControlMode(for: screen, screenPlay: screenPlay)
    let picture = pictureCoverState(
        screenPlay: screenPlay,
        activeScreen: screen,
        controlMode: resolvedControlMode,
        window: window,
        words: words
    )
    let showingPicture = hasPicture || picture != nil
    let pill = effectivePlayPill(screenPlay: screenPlay, session: session, destination: play?.destination, lowPower: lowPower, words: words)
    let arrange = padArrangeState(
        play: play,
        skin: padSetup.skin,
        orientation: padSetup.pad.mode.arrangeOrientation,
        overlayOpacity: overlayOpacity,
        stickBehavior: stickBehavior,
        hapticsEnabled: hapticsEnabled,
        words: words
    )
    return PlayCoverState(
        screen: screen,
        ground: showingPicture ? DishTheme.pictureGround : DishTheme.background,
        picture: picture,
        pill: pill,
        back: words.back,
        backHint: showingPicture ? words.pictureStopsHereAppKeepsRunning : "",
        trackpad: padSetup.hasTrackpad,
        gamepad: padSetup.gamepad,
        mouse: mouseCoverState(pointerRefused: play?.pointerRefused == true, words: words),
        mouseLayout: mouseSurfaceLayout(for: padSetup.size),
        touchpad: touchpadCoverState(words: words),
        pad: padSetup.pad,
        arrange: arrange,
        linkLostGuard: showingPicture ? nil : playLinkLostState(play: play, words: words),
        overlayOpacity: showingPicture ? OverlayOpacityBounds.clamp(overlayOpacity) : 1.0,
        overlayFloatingSticks: showingPicture && stickBehavior == .floatingTethered,
        overlayHapticsEnabled: hapticsEnabled,
        hasPhysicalController: hasPhysicalController
    )
}

private struct PlayPadSetup {
    let skin: PadSkin
    let hasTrackpad: Bool
    let gamepad: GamepadCoverState
    let size: CGSize
    let pad: PadLayout
}

private func resolvePlayPadSetup(
    play: PlayFacts?,
    window: WindowFacts,
    playSize: CGSize?,
    words: L10n
) -> PlayPadSetup {
    let emulateAs = play?.emulateAs ?? InputKind.onScreen.defaultEmulation
    let skin = play?.skin ?? PadSkin(emulatedPad: emulateAs)
    let hasTrackpad = skin.hasTouchpad || emulateAs.hasTouchpad
    let gamepad = gamepadCoverState(skin: skin, words: words)
    let features = PadSkinFeatures(hasTrackpad: hasTrackpad, hasLightbar: gamepad.hasLightbar, hasMicMute: gamepad.hasMicMute)
    let size = effectivePlaySize(playSize, fallback: window)
    let pad = padLayout(window, playSize: size, features: features)
    return PlayPadSetup(skin: skin, hasTrackpad: hasTrackpad, gamepad: gamepad, size: size, pad: pad)
}

private func touchpadCoverState(words: L10n) -> TouchpadCoverState {
    TouchpadCoverState(
        symbol: PlaySymbol.touchpad,
        eyebrow: words.carriesTouchpad,
        click: words.click,
        hint: words.touchpadHint
    )
}

private func defaultControlMode(for screen: PlayScreen, screenPlay: ScreenPlayFacts) -> PlayControlMode {
    switch screen {
    case .gamepad: .gamepad
    case .mouse, .touchpad: .trackpad
    case .picture:
        if screenPlay.pictureSessionInputMode == .desktop {
            screenPlay.pictureDesktopTouchStyle == .directTouch ? .directTouch : .trackpad
        } else {
            .none
        }
    }
}

private func mouseCoverState(pointerRefused: Bool, words: L10n) -> MouseCoverState {
    MouseCoverState(
        symbol: PlaySymbol.mouse,
        eyebrow: words.mouse,
        left: words.mouseLeft,
        scroll: words.scroll,
        right: words.mouseRight,
        hint: words.mouseHint,
        pointerRefusedTitle: pointerRefused ? words.uipiPointerRefusedTitle : nil,
        pointerRefusedDetail: pointerRefused ? words.uipiPointerRefusedDetail : nil
    )
}

/// Builds `PadArrangeState` directly from persisted `OnScreenPadPreferencesFact`
/// so the On-screen controller's hardware detail page (`ControllerPage`) can
/// open `PadArrangeView` without opening a live play cover (D-88).
func onScreenPadArrangeState(
    preferences: OnScreenPadPreferencesFact,
    orientation: PadArrangeOrientation = .landscape,
    overlayOpacity: Double = OverlayOpacityBounds.defaultOpacity,
    stickBehavior: PadStickBehavior = .floatingTethered,
    hapticsEnabled: Bool = true,
    words: L10n = .app
) -> PadArrangeState {
    let arrangement = orientation == .landscape ? preferences.landscapeArrangement : preferences.uprightArrangement
    return PadArrangeState(
        title: words.arrangeControls,
        skinTitle: words.padSkinTitle,
        doneTitle: words.done,
        resetTitle: words.resetLayout,
        sizeLabel: words.sizeLabel,
        showTitle: words.showControl,
        hideTitle: words.hideControl,
        opacityLabel: words.overlayOpacityLabel,
        overlayOpacity: overlayOpacity,
        stickModeLabel: words.stickModeLabel,
        stickFloatingTitle: words.stickModeFloating,
        stickFixedTitle: words.stickModeFixed,
        stickBehavior: stickBehavior,
        feedbackLabel: words.padFeedbackLabel,
        hapticsEnabled: hapticsEnabled,
        skin: preferences.skin,
        skinOptions: PadSkin.allCases.map { PadSkinOption(skin: $0, title: padSkinTitle($0, words: words)) },
        orientation: orientation,
        arrangement: arrangement,
        clusterTitles: clusterTitles(words: words)
    )
}

private func padArrangeState(
    play: PlayFacts?,
    skin: PadSkin,
    orientation: PadArrangeOrientation,
    overlayOpacity: Double,
    stickBehavior: PadStickBehavior,
    hapticsEnabled: Bool,
    words: L10n
) -> PadArrangeState {
    let arrangement = orientation == .landscape
        ? (play?.landscapeArrangement ?? PadSkinArrangement())
        : (play?.uprightArrangement ?? PadSkinArrangement())
    return PadArrangeState(
        title: words.arrangeControls,
        skinTitle: words.padSkinTitle,
        doneTitle: words.done,
        resetTitle: words.resetLayout,
        sizeLabel: words.sizeLabel,
        showTitle: words.showControl,
        hideTitle: words.hideControl,
        opacityLabel: words.overlayOpacityLabel,
        overlayOpacity: overlayOpacity,
        stickModeLabel: words.stickModeLabel,
        stickFloatingTitle: words.stickModeFloating,
        stickFixedTitle: words.stickModeFixed,
        stickBehavior: stickBehavior,
        feedbackLabel: words.padFeedbackLabel,
        hapticsEnabled: hapticsEnabled,
        skin: skin,
        skinOptions: PadSkin.allCases.map { PadSkinOption(skin: $0, title: padSkinTitle($0, words: words)) },
        orientation: orientation,
        arrangement: arrangement,
        clusterTitles: clusterTitles(words: words)
    )
}

private func playLinkLostState(play: PlayFacts?, words: L10n) -> PlayLinkLostState? {
    guard play?.linkLost == true else { return nil }
    return PlayLinkLostState(
        title: words.connectionLost,
        body: words.offlinePlayGuardBody,
        reconnectTitle: words.reconnect,
        leaveTitle: words.leave
    )
}

func padSkinTitle(_ skin: PadSkin, words: L10n = .app) -> String {
    switch skin {
    case .xbox: words.skinXbox
    case .xbox360: words.skinXbox360
    case .playStation: words.skinPlayStation
    case .dualSense: words.skinDualSense
    case .switchPro: words.skinSwitch
    }
}

private func clusterTitles(words: L10n) -> [PadCluster: String] {
    [
        .leftStick: words.clusterLeftStick,
        .leftClickStick: words.clusterLeftClickStick,
        .dpad: words.clusterDpad,
        .faceButtons: words.clusterFaceButtons,
        .rightStick: words.clusterRightStick,
        .rightClickStick: words.clusterRightClickStick,
        .shoulders: words.clusterShoulders,
        .triggers: words.clusterTriggers,
        .centerButtons: words.clusterCenter,
        .trackpad: words.clusterTouchpad
    ]
}

/// "Living Room PC" and its latency, or the low-power countdown's last
/// seconds; a PC that stopped answering or is being reached for says so.
func playPill(
    _ session: SessionFact?,
    destination: DestinationFact? = nil,
    lowPower: LowPowerFact = .idle,
    words: L10n = .app
) -> PlayPillState? {
    guard let session else { return destinationPill(destination, words: words) }
    switch session.phase {
    case .streaming:
        let latency = session.latencyMs.map(words.latency) ?? words.streaming
        let detail = lowPower.countdown.map(words.lowPowerIn) ?? latency
        return PlayPillState(pcName: session.pcName, detail: detail, mark: .dot(DishTheme.success), detailColor: DishTheme.success)
    case .stoppedResponding:
        return PlayPillState(
            pcName: session.pcName,
            detail: words.stoppedResponding,
            mark: .dot(DishTheme.error),
            detailColor: DishTheme.error
        )
    case .reconnecting:
        return PlayPillState(pcName: session.pcName, detail: words.connecting, mark: .busy, detailColor: DishTheme.muted)
    case .failed:
        return PlayPillState(
            pcName: session.pcName,
            detail: words.connectionLost,
            mark: .dot(DishTheme.error),
            detailColor: DishTheme.error
        )
    }
}

private func destinationPill(_ destination: DestinationFact?, words: L10n) -> PlayPillState? {
    guard let destination else { return nil }
    switch destination.health {
    case .online:
        return PlayPillState(pcName: destination.name, detail: words.online, mark: .dot(DishTheme.success), detailColor: DishTheme.success)
    case .connecting:
        return PlayPillState(pcName: destination.name, detail: words.connecting, mark: .busy, detailColor: DishTheme.muted)
    case .lost:
        return PlayPillState(
            pcName: destination.name,
            detail: words.connectionLost,
            mark: .dot(DishTheme.error),
            detailColor: DishTheme.error
        )
    }
}

func playScreenTitle(_ screen: PlayScreen, words: L10n = .app) -> String {
    switch screen {
    case .picture: words.noControls
    case .gamepad: words.gamepad
    case .touchpad: words.carriesTouchpad
    case .mouse: words.mouse
    }
}

func playScreenSymbol(_ screen: PlayScreen) -> String {
    switch screen {
    case .picture: DishSymbol.picture
    case .gamepad: "gamecontroller"
    case .touchpad: PlaySymbol.touchpad
    case .mouse: PlaySymbol.mouse
    }
}
