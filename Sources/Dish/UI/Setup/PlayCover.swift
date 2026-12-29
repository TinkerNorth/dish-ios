// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// The play cover: D-96..D-108 full-screen live PC picture ground with 5-mode
/// translucent superimposed controls (`Clean`, `Trackpad`, `Direct touch`,
/// `Gamepad`, `Hybrid`), `UIKeyInput` soft keyboard proxy (`PlayImeProxyView`)
/// in BOTH Game & Desktop modes, system-edge gesture deferral (`PlayEdgeDeferralHost`),
/// 2-row Command Overlay, 14-field opt-in Live Telemetry HUD, and link-loss guard.
struct PlayCover: View {
    let screen: PlayScreen

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var playSize = CGSize.zero
    @State private var controlMode: PlayControlMode?

    var body: some View {
        let screenPlay = model.screenPlayFacts
        let state = playCoverState(
            play: model.playFacts,
            sessions: [],
            lowPower: .idle,
            screenPlay: screenPlay,
            screen: screen,
            window: window,
            playSize: playSize,
            overlayOpacity: model.playOverlayOpacity,
            stickBehavior: model.padStickBehavior,
            hapticsEnabled: model.padHapticsEnabled,
            controlMode: controlMode,
            hasPhysicalController: model.hasPhysicalControllerConnected
        )
        PlayCoverBody(
            state: state,
            actions: actions(skin: state.arrange.skin, orientation: state.arrange.orientation, screenPlay: screenPlay),
            frameSource: model.activePictureFrameSource(),
            takePictureFrame: { model.takeLatestPictureFrameWithHdr() },
            onMeasure: { playSize = $0 },
            livePill: { PlayLivePillObserver(buttonSize: $0) },
            liveTelemetryHud: { picture in PlayTelemetryHudObserver(picture: picture) }
        )
        .background {
            PlayEdgeDeferralHost()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .dimLayer()
        .onAppear { handleAppear(screenPlay: screenPlay) }
        .onDisappear(perform: handleDisappear)
        .onChange(of: voiceOverEnabled, initial: true) { _, active in
            model.setPictureVoiceOverActive(active)
        }
        .onChange(of: screenPlay.pictureOverlayVisible, initial: true) { _, visible in
            model.setHardwareOverlayVisible(visible)
        }
        .onChange(of: model.hasPhysicalControllerConnected) { _, connected in
            handlePhysicalControllerChanged(connected: connected)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .environment(\.colorScheme, .dark)
    }

    private func actions(
        skin: PadSkin,
        orientation: PadArrangeOrientation,
        screenPlay: ScreenPlayFacts
    ) -> PlayActions {
        var result = makeCorePlayActions(skin: skin, orientation: orientation, screenPlay: screenPlay)
        result.toggleInputMode = { model.toggleSessionInputMode() }
        result.setDesktopTouchStyle = model.setDesktopTouchStyle
        result.switchPictureApp = model.switchActivePictureApp
        result.sendDesktopKey = { down, usage, mods in model.sendDesktopKeyboard(down: down, hidUsage: usage, modifiers: mods) }
        result.sendDesktopText = { model.sendDesktopText($0) }
        result.sendDesktopPointerAbs = { x, y, buttons in model.sendDesktopPointerAbs(xNorm: x, yNorm: y, buttons: buttons) }
        result.sendDesktopPointerRel = { dx, dy, buttons, sv, sh in
            model.sendDesktopPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: sv, scrollH: sh)
        }
        result.sendDesktopTouch = { model.sendDesktopTouch($0) }
        result.sendDesktopPen = { model.sendDesktopPen($0) }
        result.updateViewportTransform = { zoom, panX, panY in
            model.updatePictureViewportTransform(zoom: zoom, panX: panX, panY: panY)
        }
        result.updateQuickSettings = model.updateActivePictureQuickSettings
        result.resetQuickSettings = model.resetActivePictureQuickSettings
        result.saveSessionForGame = model.saveActiveSessionSettingsForCurrentGame
        result.saveSessionForPc = model.saveActiveSessionSettingsForCurrentPc
        result.applyDiagnosticFix = model.applyActivePictureDiagnosticFix
        result.noteOverlayInteraction = model.notePictureOverlayInteraction
        result.overlaySheets = makeOverlaySheetActions(pcId: screenPlay.activePicturePcId)
        return result
    }

    private func makeOverlaySheetActions(pcId: String?) -> PlayOverlaySheetActions {
        guard let pcId else { return PlayOverlaySheetActions() }
        return PlayOverlaySheetActions(
            setLocalAudioMuted: { model.setLocalAudioMuted($0, for: pcId) },
            setAudioStreamRoute: { model.setAudioStreamRoute($0, for: pcId) },
            selectVideoTarget: { model.setScreenVideoTarget($0, on: pcId) },
            pullScreenHere: { model.showScreenHere(on: pcId) },
            stopStreamingOnTv: { model.stopScreenStreaming(on: pcId) },
            startTargetsPolling: { model.startScreenTargetsPolling(for: pcId) },
            stopTargetsPolling: { model.stopScreenTargetsPolling(for: pcId) },
            switchMultiStreamDisplay: { model.switchMultiStreamDisplay($0, on: pcId) },
            updateStreamInputPolicy: { streamId, policy in model.updateStreamInputPolicy(policy, streamId: streamId, on: pcId) },
            kickPeerStream: { model.stopPeerStream($0, on: pcId) },
            setRosterPanicMute: { model.setRosterPanicMute($0, on: pcId) }
        )
    }

    private func makeCorePlayActions(
        skin: PadSkin,
        orientation: PadArrangeOrientation,
        screenPlay: ScreenPlayFacts
    ) -> PlayActions {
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
            setOverlayOpacity: model.setPlayOverlayOpacity,
            setStickBehavior: model.setPadStickBehavior,
            setPadHaptics: model.setPadHapticsEnabled,
            setHybridPreset: model.setPadHybridPreset,
            selectControlMode: { selectControlMode($0, screenPlay: screenPlay) },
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
            setOverlayPaused: model.setPictureOverlayPaused
        )
    }

    private func handleAppear(screenPlay: ScreenPlayFacts) {
        model.pageAppeared(.play)
        model.startHardwareKeyboardMouse()
        PadHapticsEngine.shared.prepare()
        if let pcId = screenPlay.activePicturePcId, controlMode == nil {
            controlMode = model.resolvedPlayControlMode(
                for: pcId,
                appId: screenPlay.pictureAppId,
                isDesktop: screenPlay.pictureAppIsDesktop
            )
        }
    }

    private func handleDisappear() {
        model.pageDisappeared(.play)
        model.stopHardwareKeyboardMouse()
    }

    private func handlePhysicalControllerChanged(connected: Bool) {
        guard connected else { return }
        controlMode = PlayControlMode.none
        navigation.showToast(ToastMessage(message: L10n.app.controllerConnectedHiddenToast, tone: .notice))
    }

    private func selectControlMode(_ mode: PlayControlMode, screenPlay: ScreenPlayFacts) {
        controlMode = mode
        if let pcId = screenPlay.activePicturePcId {
            model.rememberPlayControlMode(mode, for: pcId, appId: screenPlay.pictureAppId)
        }
        if mode.showsGamepad {
            navigation.send(.openPlay(.gamepad))
        } else {
            navigation.send(.openPlay(.picture))
        }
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
/// D-105 14-field Live Telemetry HUD so `PlayCover` and 120 Hz touch layers stay calm.
private struct PlayTelemetryHudObserver: View {
    let picture: PictureCoverState

    @Environment(AppModel.self) private var model

    var body: some View {
        let hud = telemetryHudState(
            stats: model.livePictureTelemetry(for: picture.pcId),
            snapshot: model.screenTelemetrySnapshot(for: picture.pcId),
            audioHealth: model.audioStreamHealth(for: picture.pcId),
            audioFacts: model.screenPlayFacts.pictureAudioStreamFacts,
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
    @State private var keyboardVisible = false

    var body: some View {
        ZStack {
            groundLayer
            if let picture = state.picture {
                pictureTouchLayers(picture)
            } else {
                standaloneScreen
            }
            if let picture = state.picture {
                pictureChromeLayer(picture)
            }
            if arranging {
                PadArrangeView(
                    state: state.arrange,
                    selectSkin: actions.selectSkin,
                    updateCluster: actions.updateCluster,
                    setOverlayOpacity: actions.setOverlayOpacity,
                    setStickBehavior: actions.setStickBehavior,
                    setHapticsEnabled: actions.setPadHaptics,
                    reset: actions.resetArrangement,
                    done: { arranging = false }
                )
            }
            if let guardState = state.linkLostGuard {
                PlayLinkLostOverlay(state: guardState, reconnect: actions.reconnect, leave: actions.stop)
            }
        }
        .background {
            PlayImeProxyView(
                isPresented: $keyboardVisible,
                onKey: actions.sendDesktopKey,
                onText: actions.sendDesktopText
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
        .onGeometryChange(for: CGSize.self, of: \.size) { onMeasure($0) }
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
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: handlePictureTap)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(picture.overlay.title))
            .accessibilityIdentifier("play.pictureSurface")
        } else {
            state.ground.ignoresSafeArea()
        }
    }

    @ViewBuilder private func pictureTouchLayers(_ picture: PictureCoverState) -> some View {
        if let desktop = picture.desktopOverlay {
            DesktopTouchOverlay(
                state: desktop,
                overlayOpacity: state.overlayOpacity,
                onPointerAbs: actions.sendDesktopPointerAbs,
                onPointerRel: actions.sendDesktopPointerRel,
                onTouch: actions.sendDesktopTouch,
                onPen: actions.sendDesktopPen,
                onViewportChanged: actions.updateViewportTransform,
                onSummonOverlay: actions.summonOverlay
            )
        }
        if picture.showsGamepadOverlay {
            GamepadCover(state: state, actions: actions, openArrange: { arranging = true }, livePill: livePill)
                .frame(maxHeight: state.pad.band)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    @ViewBuilder private var standaloneScreen: some View {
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
            if picture.showsQuickPill {
                PlayQuickPillView(
                    menuLabel: picture.quickPillLabel,
                    keyboardLabel: picture.overlay.keyboardTitle,
                    onSummonOverlay: actions.summonOverlay,
                    onToggleKeyboard: { keyboardVisible.toggle() }
                )
                .padding(.top, DishSpace.s4)
                .padding(.trailing, DishSpace.page)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            if picture.overlayVisible {
                PictureCommandOverlay(
                    state: picture.overlay,
                    actions: actions,
                    openArrange: { arranging = true },
                    toggleKeyboard: { keyboardVisible.toggle() }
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
