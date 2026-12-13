// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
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

/// PadArrange editor labels and current per-(skin, orientation) layout.
struct PadArrangeState: Equatable {
    let title: String
    let skinTitle: String
    let doneTitle: String
    let resetTitle: String
    let sizeLabel: String
    let showTitle: String
    let hideTitle: String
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

/// The gamepad's measures: scaled safely so iPad mini 744 pt never overflows.
struct PadMetrics: Equatable {
    let stick: CGFloat
    let stickThumb: CGFloat
    let clickStick: CGFloat
    let clickStickThumb: CGFloat
    let face: CGFloat
    let dpadKey: CGFloat
    let rail: CGFloat
    let trackpad: CGSize

    /// The touchpad's two click zones: half a stick tall.
    var clickZone: CGFloat {
        stick / 2
    }

    /// The phone's, from the boards.
    static let compact = PadMetrics(
        stick: DishSize.padStick,
        stickThumb: DishSize.padStickThumb,
        clickStick: DishSize.padClickStick,
        clickStickThumb: DishSize.padClickStickThumb,
        face: DishSize.padFace,
        dpadKey: DishSize.padDpadKey,
        rail: DishSize.padRail,
        trackpad: CGSize(width: DishSize.padTrackpadWidth, height: DishSize.padTrackpadHeight)
    )

    /// An iPad's on its side (>= 900 pt wide), which has the room both ways.
    static let regular = PadMetrics(
        stick: DishSize.padStickRegular,
        stickThumb: DishSize.padStickThumbRegular,
        clickStick: DishSize.padClickStickRegular,
        clickStickThumb: DishSize.padClickStickThumbRegular,
        face: DishSize.padFaceRegular,
        dpadKey: DishSize.padDpadKeyRegular,
        rail: DishSize.padRailRegular,
        trackpad: CGSize(width: DishSize.padTrackpadWidthRegular, height: DishSize.padTrackpadHeightRegular)
    )

    /// Uniformly scales metrics down for narrow windows like iPad mini 744 pt.
    func scaled(by factor: CGFloat) -> PadMetrics {
        PadMetrics(
            stick: (stick * factor).rounded(),
            stickThumb: (stickThumb * factor).rounded(),
            clickStick: (clickStick * factor).rounded(),
            clickStickThumb: (clickStickThumb * factor).rounded(),
            face: (face * factor).rounded(),
            dpadKey: (dpadKey * factor).rounded(),
            rail: (rail * factor).rounded(),
            trackpad: CGSize(width: (trackpad.width * factor).rounded(), height: (trackpad.height * factor).rounded())
        )
    }
}

/// How the gamepad stands in its window: its measures, and the band along
/// the bottom it keeps its landscape arrangement in when the window is upright.
struct PadLayout: Equatable {
    let metrics: PadMetrics
    /// The band's height; nil fills the window.
    let band: CGFloat?
}

/// Minimum landscape width before switching to full regular iPad control sizes
/// (prevents iPad mini 744 pt and narrow split-view overflow).
private let regularPadMinWidthPoints: CGFloat = 900
private let compactSafeWidthPoints: CGFloat = 820

/// On its side the gamepad fills the window, using `.regular` where both size
/// classes are regular AND width >= 900 pt. Narrower portrait/split windows
/// (such as iPad mini at 744 pt) scale `.compact` cleanly to prevent overflow.
func padLayout(_ window: WindowFacts) -> PadLayout {
    switch window.shape {
    case .landscape:
        return PadLayout(metrics: landscapeMetrics(window), band: nil)
    case .portrait:
        let scale = window.widthPoints < compactSafeWidthPoints
            ? max(0.76, min(1.0, window.widthPoints / compactSafeWidthPoints))
            : 1.0
        let metrics = scale < 0.99 ? PadMetrics.compact.scaled(by: scale) : PadMetrics.compact
        return PadLayout(metrics: metrics, band: DishSize.padUprightHeight)
    }
}

private func landscapeMetrics(_ window: WindowFacts) -> PadMetrics {
    switch (window.width, window.height) {
    case (.regular, .regular) where window.widthPoints >= regularPadMinWidthPoints:
        .regular
    case (.regular, .regular), (.compact, _), (_, .compact):
        .compact
    }
}

/// Everything a play cover draws, whichever screen is up.
struct PlayCoverState: Equatable {
    let screen: PlayScreen
    /// Nil while no session is up.
    let pill: PlayPillState?
    /// The way out, named for VoiceOver.
    let back: String
    /// The gamepad carries the emulated pad's touchpad.
    let trackpad: Bool
    let gamepad: GamepadCoverState
    let mouse: MouseCoverState
    let touchpad: TouchpadCoverState
    /// How the gamepad stands in the window the scene read.
    let pad: PadLayout
    /// Per-(skin, orientation) PadArrange state.
    let arrange: PadArrangeState
    /// Link-loss guard overlay after 5 s disconnect grace.
    let linkLostGuard: PlayLinkLostState?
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
func playCoverState(facts: ShellFacts, screen: PlayScreen, window: WindowFacts, words: L10n = .app) -> PlayCoverState {
    playCoverState(play: facts.play, session: facts.session, screen: screen, window: window, words: words)
}

func playCoverState(
    play: PlayFacts?,
    session: SessionFact?,
    lowPower: LowPowerFact = .idle,
    screen: PlayScreen,
    window: WindowFacts,
    words: L10n = .app
) -> PlayCoverState {
    let emulateAs = play?.emulateAs ?? InputKind.onScreen.defaultEmulation
    let skin = play?.skin ?? PadSkin(emulatedPad: emulateAs)
    let pointerRefused = play?.pointerRefused == true
    return PlayCoverState(
        screen: screen,
        pill: playPill(session, destination: play?.destination, lowPower: lowPower, words: words),
        back: words.back,
        trackpad: skin.hasTouchpad || emulateAs.hasTouchpad,
        gamepad: gamepadCoverState(skin: skin, words: words),
        mouse: MouseCoverState(
            symbol: PlaySymbol.mouse,
            eyebrow: words.mouse,
            left: words.mouseLeft,
            scroll: words.scroll,
            right: words.mouseRight,
            hint: words.mouseHint,
            pointerRefusedTitle: pointerRefused ? words.uipiPointerRefusedTitle : nil,
            pointerRefusedDetail: pointerRefused ? words.uipiPointerRefusedDetail : nil
        ),
        touchpad: TouchpadCoverState(
            symbol: PlaySymbol.touchpad,
            eyebrow: words.carriesTouchpad,
            click: words.click,
            hint: words.touchpadHint
        ),
        pad: padLayout(window),
        arrange: padArrangeState(play: play, skin: skin, window: window, words: words),
        linkLostGuard: playLinkLostState(play: play, words: words)
    )
}

private func padArrangeState(play: PlayFacts?, skin: PadSkin, window: WindowFacts, words: L10n) -> PadArrangeState {
    let orientation: PadArrangeOrientation = window.shape == .landscape ? .landscape : .upright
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
        .leftClickStick: words.clusterLeftStick,
        .dpad: words.clusterDpad,
        .faceButtons: words.clusterFaceButtons,
        .rightStick: words.clusterRightStick,
        .rightClickStick: words.clusterRightStick,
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
    case .gamepad: words.gamepad
    case .touchpad: words.carriesTouchpad
    case .mouse: words.mouse
    }
}

func playScreenSymbol(_ screen: PlayScreen) -> String {
    switch screen {
    case .gamepad: "gamecontroller"
    case .touchpad: PlaySymbol.touchpad
    case .mouse: PlaySymbol.mouse
    }
}
