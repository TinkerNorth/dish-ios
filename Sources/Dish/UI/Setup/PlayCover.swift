// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// The play cover: D-96 zero-chrome-at-rest live PC picture ground plus optional
/// touch layer (none, gamepad with 5 skins + PadArrange, touchpad, or Protocol v5
/// mouse), on-demand translucent Command Overlay, opt-in 2 Hz Live Telemetry HUD,
/// transient non-blocking status banner, and link-loss guard overlay.
struct PlayCover: View {
    let screen: PlayScreen

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var playSize = CGSize.zero

    var body: some View {
        let state = playCoverState(
            play: model.playFacts,
            sessions: [],
            lowPower: .idle,
            screenPlay: model.screenPlayFacts,
            screen: screen,
            window: window,
            playSize: playSize
        )
        PlayCoverBody(
            state: state,
            actions: actions(skin: state.arrange.skin, orientation: state.arrange.orientation),
            frameSource: model.activePictureFrameSource(),
            takePictureFrame: { model.takeLatestPictureFrameWithHdr() },
            onMeasure: { playSize = $0 },
            livePill: { PlayLivePillObserver(buttonSize: $0) },
            liveTelemetryHud: { picture in PlayTelemetryHudObserver(picture: picture) }
        )
        .dimLayer()
        .onAppear(perform: handleAppear)
        .onDisappear(perform: handleDisappear)
        .onChange(of: voiceOverEnabled, initial: true) { _, active in
            model.setPictureVoiceOverActive(active)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .environment(\.colorScheme, .dark)
    }

    private func actions(skin: PadSkin, orientation: PadArrangeOrientation) -> PlayActions {
        PlayActions(
            pad: { model.onScreenPad($0) },
            touch: { model.onScreenTouch($0) },
            tap: model.tapOnScreenTouchpad,
            stop: stop,
            selectSkin: model.setPadSkin,
            updateCluster: { cluster, layout in
                model.updatePadCluster(
                    skin: skin,
                    orientation: orientation,
                    cluster: cluster,
                    offsetX: layout.offsetX,
                    offsetY: layout.offsetY,
                    scale: layout.scale,
                    visible: layout.visible
                )
            },
            resetArrangement: { model.resetPadArrange(skin: skin, orientation: orientation) },
            reconnect: model.reconnectPlayTarget,
            selectScreen: selectScreen,
            togglePictureSound: model.togglePicturePlaySound,
            toggleTelemetryHud: model.togglePictureTelemetryHud,
            closePictureApp: model.closeActivePictureApp,
            forceClosePictureApp: model.forceCloseActivePictureApp,
            dismissStillRunning: model.dismissActiveStillRunningNotice,
            toggleOverlay: model.togglePictureOverlay,
            summonOverlay: model.summonPictureOverlay,
            dismissOverlay: model.dismissPictureOverlay,
            setOverlayPaused: model.setPictureOverlayPaused,
            toggleInputMode: { model.toggleSessionInputMode() },
            setDesktopTouchStyle: model.setDesktopTouchStyle,
            switchPictureApp: model.switchActivePictureApp,
            sendDesktopKey: { down, usage in model.sendDesktopKeyboard(down: down, hidUsage: usage) },
            sendDesktopText: { model.sendDesktopText($0) },
            sendDesktopPointerAbs: { x, y, buttons in model.sendDesktopPointerAbs(xNorm: x, yNorm: y, buttons: buttons) },
            sendDesktopPointerRel: { dx, dy, buttons, sv, sh in
                model.sendDesktopPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: sv, scrollH: sh)
            },
            updateQuickSettings: model.updateActivePictureQuickSettings,
            resetQuickSettings: model.resetActivePictureQuickSettings,
            saveSessionForGame: model.saveActiveSessionSettingsForCurrentGame,
            saveSessionForPc: model.saveActiveSessionSettingsForCurrentPc,
            applyDiagnosticFix: model.applyActivePictureDiagnosticFix
        )
    }

    private func handleAppear() {
        model.pageAppeared(.play)
        model.startHardwareKeyboardMouse()
    }

    private func handleDisappear() {
        model.pageDisappeared(.play)
        model.stopHardwareKeyboardMouse()
    }

    private func selectScreen(_ next: PlayScreen) {
        navigation.send(.openPlay(next))
    }

    private func stop() {
        navigation.send(.closePlay)
    }
}

/// Leaf observer isolating 1 Hz RTT and low-power countdown ticks strictly to
/// controller-only `PlayPill` so 120 Hz play controls never re-evaluate.
private struct PlayLivePillObserver: View {
    let buttonSize: CGFloat

    @Environment(AppModel.self) private var model

    var body: some View {
        let play = model.playFacts
        let session = playTargetSession(play: play, sessions: model.sessionFacts.sessions)
        let pill = effectivePlayPill(
            screenPlay: model.screenPlayFacts,
            session: session,
            destination: play?.destination,
            lowPower: model.sessionFacts.lowPower
        )
        StaticPlayPill(pill: pill, buttonSize: buttonSize)
    }
}

/// Leaf observer isolating 2 Hz numeric telemetry ticks strictly to the opt-in
/// D-96 Live Telemetry HUD so `PlayCover` and 120 Hz touch layers stay completely calm.
private struct PlayTelemetryHudObserver: View {
    let picture: PictureCoverState

    @Environment(AppModel.self) private var model

    var body: some View {
        let hud = telemetryHudState(
            stats: model.livePictureTelemetry(for: picture.pcId),
            audioState: picture.telemetryAudioState,
            condensed: picture.telemetryCondensed
        )
        if let hud {
            PictureTelemetryHudView(state: hud, topOffset: picture.telemetryTopOffset)
        }
    }
}

struct PlayCoverBody<LivePill: View, LiveTelemetryHud: View>: View {
    let state: PlayCoverState
    let actions: PlayActions
    var frameSource: PictureFrameSource?
    var takePictureFrame: @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)? = { nil }
    var onMeasure: @MainActor (CGSize) -> Void = { _ in }
    @ViewBuilder let livePill: (CGFloat) -> LivePill
    @ViewBuilder let liveTelemetryHud: (PictureCoverState) -> LiveTelemetryHud

    @State private var arranging = false
    @State private var desktopKeyboardVisible = false
    @State private var desktopZoomScale: CGFloat = 1.0

    var body: some View {
        ZStack {
            groundLayer
            screen
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGSize.self, of: \.size) { onMeasure($0) }
            if let picture = state.picture {
                pictureChromeLayer(picture)
            }
            if arranging {
                PadArrangeView(
                    state: state.arrange,
                    selectSkin: actions.selectSkin,
                    updateCluster: actions.updateCluster,
                    reset: actions.resetArrangement,
                    done: { arranging = false }
                )
            }
            if let guardState = state.linkLostGuard {
                PlayLinkLostOverlay(state: guardState, reconnect: actions.reconnect, leave: actions.stop)
            }
        }
        .focusable(state.picture != nil)
        .onKeyPress(.escape) { handleEscapeKey() }
        .onKeyPress(characters: CharacterSet(charactersIn: "mM")) { _ in handleMenuKey() }
        .onChange(of: state.screen) { _, newScreen in
            if newScreen != .gamepad {
                arranging = false
            }
        }
    }

    @ViewBuilder private var groundLayer: some View {
        if let picture = state.picture {
            ZStack {
                state.ground.ignoresSafeArea()
                PictureSurfaceView(
                    frameSource: frameSource,
                    takeLatestFrame: takePictureFrame,
                    maxFps: picture.maxFps,
                    isActive: true
                )
                .scaleEffect(desktopZoomScale)
                .ignoresSafeArea()
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: handlePictureTap)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(picture.overlay.title))
            .accessibilityIdentifier("play.pictureSurface")
        } else {
            state.ground.ignoresSafeArea()
        }
    }

    @ViewBuilder private var screen: some View {
        switch state.screen {
        case .picture:
            EmptyView()
        case .gamepad:
            GamepadCover(state: state, actions: actions, openArrange: { arranging = true }, livePill: livePill)
                .frame(maxHeight: state.pad.band)
                .frame(maxHeight: .infinity, alignment: .bottom)
        case .touchpad:
            TouchpadCover(state: state, actions: actions, livePill: livePill)
                .padding(.horizontal, DishSpace.page)
        case .mouse:
            MouseCover(state: state, actions: actions, livePill: livePill)
                .padding(.horizontal, DishSpace.page)
        }
    }

    private func pictureChromeLayer(_ picture: PictureCoverState) -> some View {
        ZStack {
            if let desktop = picture.desktopOverlay {
                DesktopTouchOverlay(
                    state: desktop,
                    keyboardVisible: $desktopKeyboardVisible,
                    zoomScale: $desktopZoomScale,
                    onPointerAbs: actions.sendDesktopPointerAbs,
                    onPointerRel: actions.sendDesktopPointerRel,
                    onKey: actions.sendDesktopKey,
                    onText: actions.sendDesktopText,
                    onSummonOverlay: actions.summonOverlay
                )
            }
            if picture.telemetryHudEnabled {
                liveTelemetryHud(picture)
                    .padding(.top, DishSpace.s4)
                    .padding(.leading, DishSpace.page)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            pictureBannerOrDiagnostic(picture)
            if picture.showsSummonHandle {
                PictureSummonHandle(label: picture.summonHandleLabel, summon: actions.summonOverlay)
                    .padding(.top, DishSpace.s2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            if picture.overlayVisible {
                PictureCommandOverlay(
                    state: picture.overlay,
                    actions: actions,
                    openArrange: { arranging = true },
                    toggleKeyboard: { desktopKeyboardVisible.toggle() }
                )
                .transition(.opacity)
            }
        }
        .animation(DishMotion.pressOut, value: picture.overlayVisible)
    }

    @ViewBuilder
    private func pictureBannerOrDiagnostic(_ picture: PictureCoverState) -> some View {
        if let banner = picture.banner {
            PictureBannerView(
                state: banner,
                forceClose: actions.forceClosePictureApp,
                dismiss: actions.dismissStillRunning,
                setDialogOpen: actions.setOverlayPaused
            )
            .padding(.top, DishSpace.s4)
            .padding(.horizontal, DishSpace.page)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if let diagnostic = picture.diagnosticBanner {
            PictureDiagnosticBannerView(state: diagnostic, apply: actions.applyDiagnosticFix)
                .padding(.top, DishSpace.s4)
                .padding(.horizontal, DishSpace.page)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func handlePictureTap() {
        if state.screen == .picture {
            actions.toggleOverlay()
        } else {
            actions.summonOverlay()
        }
    }

    private func handleEscapeKey() -> KeyPress.Result {
        guard let picture = state.picture else { return .ignored }
        if picture.overlayVisible {
            actions.dismissOverlay()
        } else {
            actions.summonOverlay()
        }
        return .handled
    }

    private func handleMenuKey() -> KeyPress.Result {
        guard state.picture != nil else { return .ignored }
        actions.toggleOverlay()
        return .handled
    }
}

extension PlayCoverBody where LivePill == StaticPlayPill, LiveTelemetryHud == EmptyView {
    init(state: PlayCoverState, actions: PlayActions, onMeasure: @escaping @MainActor (CGSize) -> Void = { _ in }) {
        self.init(
            state: state,
            actions: actions,
            frameSource: nil,
            takePictureFrame: { nil },
            onMeasure: onMeasure,
            livePill: { buttonSize in
                StaticPlayPill(pill: state.pill, buttonSize: buttonSize)
            },
            liveTelemetryHud: { _ in EmptyView() }
        )
    }
}

private struct PlayLinkLostOverlay: View {
    let state: PlayLinkLostState
    let reconnect: @MainActor () -> Void
    let leave: @MainActor () -> Void

    var body: some View {
        ZStack {
            DishTheme.scrim.ignoresSafeArea()
            VStack(spacing: DishSpace.s6) {
                RowGlyph(symbol: DishSymbol.warning, tint: DishTheme.error, fill: DishTheme.errorDim)
                Text(state.title)
                    .font(DishFont.title)
                    .foregroundStyle(DishTheme.onSurface)
                Text(state.body)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
                    .multilineTextAlignment(.center)
                HStack(spacing: DishSpace.s6) {
                    Button(state.leaveTitle, action: leave)
                        .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                    Button(state.reconnectTitle, action: reconnect)
                        .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                }
            }
            .padding(DishSpace.s12)
            .frame(maxWidth: DishSize.iPadHomeColumn)
            .background(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous).fill(DishTheme.surface))
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.contrastStroke)
            )
            .padding(DishSpace.page)
        }
    }
}

#Preview("Gamepad with the touchpad", traits: .landscapeLeft) {
    let facts = FactsPreview.playing(.gamepad, emulateAs: .dualSense)
    PlayCoverBody(state: playCoverState(facts: facts, screen: .gamepad, window: PreviewWindow.phoneOnItsSide), actions: .preview)
        .environment(\.colorScheme, .dark)
}
