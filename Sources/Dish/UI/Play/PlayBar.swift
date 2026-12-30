// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Sheet actions anchored inside `PictureCommandOverlay` so the overlay stays
/// decoupled from store environments in previews and unit tests.
struct PlayOverlaySheetActions {
    var setLocalAudioMuted: @MainActor (Bool) -> Void = { _ in }
    var setAudioStreamRoute: @MainActor (PlayAudioRouteChoice) -> Void = { _ in }
    var setAudioStreamSource: @MainActor (ScreenAudioSourceV8) -> Void = { _ in }
    var selectVideoTarget: @MainActor (String) -> Void = { _ in }
    var pullScreenHere: @MainActor () -> Void = {}
    var stopStreamingOnTv: @MainActor () -> Void = {}
    var startTargetsPolling: @MainActor () -> Void = {}
    var stopTargetsPolling: @MainActor () -> Void = {}
    var switchMultiStreamDisplay: @MainActor (String) -> Void = { _ in }
    var updateStreamInputPolicy: @MainActor (String, StreamInputPolicyDto) -> Void = { _, _ in }
    var kickPeerStream: @MainActor (String) -> Void = { _ in }
    var setRosterPanicMute: @MainActor (Bool) -> Void = { _ in }
    var refreshStreamsRoster: @MainActor () -> Void = {}
    var openSubmenu: @MainActor (PlayOverlaySubmenu, PlayOverlayControlID?) -> Void = { _, _ in }
    var closeSubmenu: @MainActor (PlayOverlaySubmenu) -> Void = { _ in }
    var openConfirmation: @MainActor (PlayOverlayConfirmation) -> Void = { _ in }
    var dismissConfirmation: @MainActor () -> Void = {}
    var popOverlayBack: @MainActor () -> Void = {}
    var saveVideoForGame: @MainActor () -> Void = {}
    var saveVideoForPc: @MainActor () -> Void = {}
    var resetVideoQuickSettings: @MainActor () -> Void = {}
    var saveAudioForGame: @MainActor () -> Void = {}
    var saveAudioForPc: @MainActor () -> Void = {}
    var resetAudioQuickSettings: @MainActor () -> Void = {}
}

/// Leaf observer isolating 1 Hz RTT and low-power countdown ticks strictly to
/// controller-only `PlayPill` so 120 Hz play controls never re-evaluate.
struct PlayLivePillObserver: View {
    let buttonSize: CGFloat

    @Environment(PlaySessionStore.self) private var playStore
    @Environment(ConnectionsStore.self) private var connectionsStore

    var body: some View {
        let play = playStore.playFacts
        let session = playTargetSession(play: play, sessions: connectionsStore.sessionFacts.sessions)
        let pill = effectivePlayPill(
            picture: playStore.activePictureFacts,
            overlay: playStore.playOverlayFacts,
            session: session,
            destination: play?.destination,
            lowPower: connectionsStore.sessionFacts.lowPower
        )
        StaticPlayPill(pill: pill, buttonSize: buttonSize)
    }
}

/// Leaf observer isolating 2 Hz numeric telemetry ticks strictly to the opt-in
/// D-105 14-field Live Telemetry HUD so `PlayCover` and 120 Hz touch layers stay calm.
struct PlayTelemetryHudObserver: View {
    let picture: PictureCoverState

    @Environment(PlaySessionStore.self) private var playStore

    var body: some View {
        let hud = telemetryHudState(
            stats: playStore.livePictureTelemetry(for: picture.pcId),
            snapshot: playStore.screenTelemetrySnapshot(for: picture.pcId),
            audioHealth: playStore.audioStreamHealth(for: picture.pcId),
            audioFacts: playStore.playOverlayFacts.audioStreamFacts,
            audioState: picture.telemetryAudioState,
            condensed: picture.telemetryCondensed
        )
        if let hud {
            PictureTelemetryHudView(state: hud, topOffset: picture.telemetryTopOffset)
        }
    }
}

/// What a play screen's controls and its way out do: each one an intent.
struct PlayActions {
    let pad: @MainActor (OnScreenPadEvent) -> Void
    let touch: @MainActor (TouchSurfaceEvent) -> Void
    /// A tap on the gamepad's touchpad: its click.
    let tap: @MainActor () -> Void
    let stop: @MainActor () -> Void
    let selectSkin: @MainActor (PadSkin) -> Void
    let updateCluster: @MainActor (PadCluster, PadClusterLayout) -> Void
    let resetArrangement: @MainActor () -> Void
    let setOverlayOpacity: @MainActor (Double) -> Void
    let setStickBehavior: @MainActor (PadStickBehavior) -> Void
    let setPadHaptics: @MainActor (Bool) -> Void
    let setHybridPreset: @MainActor (HybridPreset) -> Void
    let selectControlMode: @MainActor (PlayControlMode) -> Void
    let reconnect: @MainActor () -> Void
    let selectScreen: @MainActor (PlayScreen) -> Void
    let togglePictureSound: @MainActor () -> Void
    let toggleTelemetryHud: @MainActor () -> Void
    let closePictureApp: @MainActor (String) -> Void
    let forceClosePictureApp: @MainActor (String) -> Void
    let dismissStillRunning: @MainActor () -> Void
    let toggleOverlay: @MainActor () -> Void
    let summonOverlay: @MainActor () -> Void
    let dismissOverlay: @MainActor () -> Void
    let setOverlayPaused: @MainActor (Bool) -> Void
    var toggleInputMode: @MainActor () -> Void
    var setDesktopTouchStyle: @MainActor (DesktopTouchStyle) -> Void
    var switchPictureApp: @MainActor (String) -> Void
    var sendDesktopKey: @MainActor (Bool, UInt16, UInt8) -> Void
    var sendDesktopText: @MainActor (String) -> Void
    var sendDesktopPointerAbs: @MainActor (Float, Float, UInt8) -> Void
    var sendDesktopPointerRel: @MainActor (Int16, Int16, UInt8, Int16, Int16) -> Void
    var sendDesktopTouch: @MainActor ([Protocol7Wire.TouchContact]) -> Void
    var sendDesktopPen: @MainActor (Protocol7Wire.PenEvent) -> Void
    var updateViewportTransform: @MainActor (Float, Float, Float) -> Void
    var updateQuickSettings: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    var resetQuickSettings: @MainActor () -> Void
    var saveSessionForGame: @MainActor () -> Void
    var saveSessionForPc: @MainActor () -> Void
    var applyDiagnosticFix: @MainActor (StreamDiagnosticFix) -> Void
    var noteOverlayInteraction: @MainActor () -> Void = {}
    var overlaySheets = PlayOverlaySheetActions()

    init(
        pad: @escaping @MainActor (OnScreenPadEvent) -> Void,
        touch: @escaping @MainActor (TouchSurfaceEvent) -> Void,
        tap: @escaping @MainActor () -> Void,
        stop: @escaping @MainActor () -> Void,
        selectSkin: @escaping @MainActor (PadSkin) -> Void = { _ in },
        updateCluster: @escaping @MainActor (PadCluster, PadClusterLayout) -> Void = { _, _ in },
        resetArrangement: @escaping @MainActor () -> Void = {},
        setOverlayOpacity: @escaping @MainActor (Double) -> Void = { _ in },
        setStickBehavior: @escaping @MainActor (PadStickBehavior) -> Void = { _ in },
        setPadHaptics: @escaping @MainActor (Bool) -> Void = { _ in },
        setHybridPreset: @escaping @MainActor (HybridPreset) -> Void = { _ in },
        selectControlMode: @escaping @MainActor (PlayControlMode) -> Void = { _ in },
        reconnect: @escaping @MainActor () -> Void = {},
        selectScreen: @escaping @MainActor (PlayScreen) -> Void = { _ in },
        togglePictureSound: @escaping @MainActor () -> Void = {},
        toggleTelemetryHud: @escaping @MainActor () -> Void = {},
        closePictureApp: @escaping @MainActor (String) -> Void = { _ in },
        forceClosePictureApp: @escaping @MainActor (String) -> Void = { _ in },
        dismissStillRunning: @escaping @MainActor () -> Void = {},
        toggleOverlay: @escaping @MainActor () -> Void = {},
        summonOverlay: @escaping @MainActor () -> Void = {},
        dismissOverlay: @escaping @MainActor () -> Void = {},
        setOverlayPaused: @escaping @MainActor (Bool) -> Void = { _ in },
        toggleInputMode: @escaping @MainActor () -> Void = {},
        setDesktopTouchStyle: @escaping @MainActor (DesktopTouchStyle) -> Void = { _ in },
        switchPictureApp: @escaping @MainActor (String) -> Void = { _ in },
        sendDesktopKey: @escaping @MainActor (Bool, UInt16, UInt8) -> Void = { _, _, _ in },
        sendDesktopText: @escaping @MainActor (String) -> Void = { _ in },
        sendDesktopPointerAbs: @escaping @MainActor (Float, Float, UInt8) -> Void = { _, _, _ in },
        sendDesktopPointerRel: @escaping @MainActor (Int16, Int16, UInt8, Int16, Int16) -> Void = { _, _, _, _, _ in },
        sendDesktopTouch: @escaping @MainActor ([Protocol7Wire.TouchContact]) -> Void = { _ in },
        sendDesktopPen: @escaping @MainActor (Protocol7Wire.PenEvent) -> Void = { _ in },
        updateViewportTransform: @escaping @MainActor (Float, Float, Float) -> Void = { _, _, _ in },
        updateQuickSettings: @escaping @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void = { _ in },
        resetQuickSettings: @escaping @MainActor () -> Void = {},
        saveSessionForGame: @escaping @MainActor () -> Void = {},
        saveSessionForPc: @escaping @MainActor () -> Void = {},
        applyDiagnosticFix: @escaping @MainActor (StreamDiagnosticFix) -> Void = { _ in }
    ) {
        self.pad = pad
        self.touch = touch
        self.tap = tap
        self.stop = stop
        self.selectSkin = selectSkin
        self.updateCluster = updateCluster
        self.resetArrangement = resetArrangement
        self.setOverlayOpacity = setOverlayOpacity
        self.setStickBehavior = setStickBehavior
        self.setPadHaptics = setPadHaptics
        self.setHybridPreset = setHybridPreset
        self.selectControlMode = selectControlMode
        self.reconnect = reconnect
        self.selectScreen = selectScreen
        self.togglePictureSound = togglePictureSound
        self.toggleTelemetryHud = toggleTelemetryHud
        self.closePictureApp = closePictureApp
        self.forceClosePictureApp = forceClosePictureApp
        self.dismissStillRunning = dismissStillRunning
        self.toggleOverlay = toggleOverlay
        self.summonOverlay = summonOverlay
        self.dismissOverlay = dismissOverlay
        self.setOverlayPaused = setOverlayPaused
        self.toggleInputMode = toggleInputMode
        self.setDesktopTouchStyle = setDesktopTouchStyle
        self.switchPictureApp = switchPictureApp
        self.sendDesktopKey = sendDesktopKey
        self.sendDesktopText = sendDesktopText
        self.sendDesktopPointerAbs = sendDesktopPointerAbs
        self.sendDesktopPointerRel = sendDesktopPointerRel
        self.sendDesktopTouch = sendDesktopTouch
        self.sendDesktopPen = sendDesktopPen
        self.updateViewportTransform = updateViewportTransform
        self.updateQuickSettings = updateQuickSettings
        self.resetQuickSettings = resetQuickSettings
        self.saveSessionForGame = saveSessionForGame
        self.saveSessionForPc = saveSessionForPc
        self.applyDiagnosticFix = applyDiagnosticFix
    }
}

/// C3: the way out of controller-only play screens, a back chevron beside the PC pill.
/// It closes the screen and keeps the on-screen controller's binding.
struct PlayBackButton: View {
    let title: String
    var hint = ""
    var size: CGFloat = DishSize.padRound
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: DishSymbol.back)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
                .frame(width: size, height: size)
                .background(Circle().fill(DishTheme.surface))
                .overlay(Circle().stroke(DishTheme.outline, lineWidth: DishSize.padStroke))
        }
        .buttonStyle(.round)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(hint))
    }
}

/// Static fallback pill renderer for previews and tests.
struct StaticPlayPill: View {
    let pill: PlayPillState?
    let buttonSize: CGFloat

    var body: some View {
        if let pill {
            PlayPill(state: pill, symbol: satelliteSymbol, height: buttonSize)
                .layoutPriority(-1)
        }
    }
}

/// Along the top of controller-only play screens (no live PC picture): what sits
/// at its edges, the way out and the truncatable PC pill (without `.fixedSize()`,
/// so narrow 320 pt Split View and 375 pt portrait never clip Back or Arrange).
struct PlayTopBar<Pill: View, Leading: View, Trailing: View>: View {
    let state: PlayCoverState
    let actions: PlayActions
    var buttonSize: CGFloat = DishSize.padRound
    var spacing: CGFloat = DishSpace.s4
    @ViewBuilder let pill: () -> Pill
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: spacing) {
            leading()
            Spacer(minLength: DishSpace.s2)
            HStack(spacing: spacing) {
                PlayBackButton(title: state.back, hint: state.backHint, size: buttonSize, action: actions.stop)
                pill()
            }
            Spacer(minLength: DishSpace.s2)
            trailing()
        }
    }
}

/// A play screen's name at the top bar's leading edge, its glyph before it.
struct PlayEyebrow: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: DishSpace.s3) {
            Image(systemName: symbol).font(DishFont.headline).foregroundStyle(DishTheme.primary)
            SectionEyebrow(title: title, color: DishTheme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Applies per-cluster PadArrange scale and mirrored offset cleanly.
struct ClusterTransform: ViewModifier {
    let layout: PadClusterLayout
    var mirrorX = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(CGFloat(layout.scale))
            .offset(clusterOffset(layout, mirrorX: mirrorX))
    }
}

/// The four face buttons in their diamond, each `size` across.
struct FaceDiamond: View {
    let state: GamepadCoverState
    let size: CGFloat
    let verticalOverlap: CGFloat
    var overlay = false
    var hapticsEnabled = false
    let hold: @MainActor (WireButton, Bool) -> Void

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: -verticalOverlap) {
            GridRow {
                corner
                face(state.top)
                corner
            }
            GridRow {
                face(state.left)
                Color.clear.frame(width: size, height: size).allowsHitTesting(false)
                face(state.right)
            }
            GridRow {
                corner
                face(state.bottom)
                corner
            }
        }
    }

    private var corner: some View {
        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]).allowsHitTesting(false)
    }

    private func face(_ button: FaceButtonState) -> some View {
        FaceButton(state: button, size: size, overlay: overlay, hapticsEnabled: hapticsEnabled) { hold(button.button, $0) }
    }
}
