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

    @Environment(PlaySessionStore.self) private var playStore
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(DiagnosticsStore.self) private var diagnosticsStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var playSize = CGSize.zero

    var body: some View {
        let screenPlay = playStore.screenPlayFacts
        let state = playCoverState(
            play: playStore.playFacts,
            sessions: [],
            lowPower: .idle,
            screenPlay: screenPlay,
            screen: screen,
            window: window,
            playSize: playSize,
            overlayOpacity: playStore.playOverlayOpacity,
            stickBehavior: playStore.padStickBehavior,
            hapticsEnabled: playStore.padHapticsEnabled,
            controlMode: playStore.activePlayControlMode(for: screenPlay),
            hasPhysicalController: controllersStore.hasPhysicalControllerConnected
        )
        let router = PlayActionRouter(playStore: playStore, controllersStore: controllersStore, navigation: navigation)
        PlayCoverBody(
            state: state,
            actions: router.makeActions(skin: state.arrange.skin, orientation: state.arrange.orientation, screenPlay: screenPlay),
            frameSource: playStore.activePictureFrameSource(),
            takePictureFrame: { playStore.takeLatestDecodedPictureFrame()?.asTuple },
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
        .onAppear(perform: handleAppear)
        .onDisappear(perform: handleDisappear)
        .onChange(of: voiceOverEnabled, initial: true) { _, active in
            playStore.performOverlay(.setVoiceOverActive(active))
        }
        .onChange(of: screenPlay.picturePlayOverlayStack.isBlockingRemoteInput, initial: true) { _, visible in
            playStore.performDesktopInput(.setHardwareOverlayVisible(visible))
        }
        .onChange(of: controllersStore.hasPhysicalControllerConnected) { _, connected in
            handlePhysicalControllerChanged(connected: connected, screenPlay: screenPlay)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
    }

    private func handleAppear() {
        diagnosticsStore.pageAppeared(.play)
        playStore.performDesktopInput(.startHardware)
        PadHapticsEngine.shared.prepare()
    }

    private func handleDisappear() {
        diagnosticsStore.pageDisappeared(.play)
        playStore.performDesktopInput(.stopHardware)
    }

    private func handlePhysicalControllerChanged(connected: Bool, screenPlay: ScreenPlayFacts) {
        guard connected,
              let pcId = screenPlay.activePicturePcId,
              playStore.hideGamepadOverlayForPhysicalController(
                  for: pcId,
                  appId: screenPlay.pictureAppId,
                  isDesktop: screenPlay.pictureAppIsDesktop
              ) else { return }
        navigation.showToast(ToastMessage(message: L10n.app.controllerConnectedHiddenToast, tone: .notice))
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

    @State private var standaloneArranging = false
    @State private var standaloneKeyboardVisible = false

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
            if showingArrange {
                PadArrangeView(
                    state: state.arrange,
                    selectSkin: actions.selectSkin,
                    updateCluster: actions.updateCluster,
                    setOverlayOpacity: actions.setOverlayOpacity,
                    setStickBehavior: actions.setStickBehavior,
                    setHapticsEnabled: actions.setPadHaptics,
                    reset: actions.resetArrangement,
                    done: finishArranging
                )
            }
            if let guardState = state.linkLostGuard {
                PlayLinkLostOverlay(state: guardState, reconnect: actions.reconnect, leave: actions.stop)
            }
        }
        .background {
            PlayImeProxyView(
                isPresented: keyboardPresentedBinding,
                onKey: actions.sendDesktopKey,
                onText: actions.sendDesktopText
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
        .onGeometryChange(for: CGSize.self, of: \.size) { onMeasure($0) }
        .onChange(of: state.screen) { _, newScreen in
            if newScreen != .gamepad {
                standaloneArranging = false
            }
        }
        .modifier(CloseAppDialog(state: forceCloseConfirmBinding, confirm: actions.forceClosePictureApp))
    }

    @ViewBuilder private var groundLayer: some View {
        if let picture = state.picture {
            ZStack {
                state.ground.ignoresSafeArea()
                PictureSurfaceView(
                    frameSource: frameSource,
                    takeLatestFrame: takePictureFrame,
                    maxFps: picture.maxFps,
                    streamFps: picture.streamFps,
                    pacingMode: picture.pacingMode,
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
            GamepadCover(state: state, actions: actions, openArrange: openPictureArrange, livePill: livePill)
                .frame(maxHeight: state.pad.band)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    @ViewBuilder private var standaloneScreen: some View {
        switch state.screen {
        case .picture:
            EmptyView()
        case .gamepad:
            GamepadCover(state: state, actions: actions, openArrange: { standaloneArranging = true }, livePill: livePill)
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
                    .padding(.top, picture.isRegularWidth ? DishSpace.s12 : DishSpace.s2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            if picture.showsQuickPill {
                PlayQuickPillView(
                    menuLabel: picture.quickPillLabel,
                    keyboardLabel: picture.overlay.keyboardTitle,
                    onSummonOverlay: actions.summonOverlay,
                    onToggleKeyboard: togglePictureKeyboard
                )
                .padding(.top, DishSpace.s4)
                .padding(.trailing, DishSpace.page)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            if picture.overlayVisible {
                PictureCommandOverlay(state: picture.overlay, actions: actions)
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
                requestForceClose: openForceCloseConfirm,
                dismiss: actions.dismissStillRunning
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

    private var forceCloseConfirmBinding: Binding<CloseAppConfirmState?> {
        Binding(
            get: { activeForceCloseConfirm(for: state.picture) },
            set: { next in
                if next == nil {
                    actions.overlaySheets.dismissConfirmation()
                }
            }
        )
    }

    private func openForceCloseConfirm(_ confirm: CloseAppConfirmState) {
        actions.overlaySheets.openConfirmation(.forceCloseApp(appId: confirm.id, appName: confirm.title))
    }

    private var showingArrange: Bool {
        if let picture = state.picture {
            return picture.overlay.isArranging
        }
        return standaloneArranging
    }

    private var keyboardPresentedBinding: Binding<Bool> {
        Binding(
            get: {
                if let picture = state.picture {
                    return picture.overlay.isKeyboardVisible
                }
                return standaloneKeyboardVisible
            },
            set: { shown in
                setKeyboardPresented(shown)
            }
        )
    }

    private func setKeyboardPresented(_ shown: Bool) {
        guard state.picture != nil else {
            standaloneKeyboardVisible = shown
            return
        }
        if shown {
            actions.overlaySheets.openSubmenu(.keyboard, .keyboard)
        } else {
            actions.overlaySheets.closeSubmenu(.keyboard)
        }
    }

    private func togglePictureKeyboard() {
        guard let picture = state.picture else {
            standaloneKeyboardVisible.toggle()
            return
        }
        if picture.overlay.isKeyboardVisible {
            actions.overlaySheets.closeSubmenu(.keyboard)
        } else {
            actions.overlaySheets.openSubmenu(.keyboard, .keyboard)
        }
    }

    private func openPictureArrange() {
        actions.overlaySheets.openSubmenu(.arrange, .controls)
    }

    private func finishArranging() {
        standaloneArranging = false
        if state.picture?.overlay.isArranging == true {
            actions.overlaySheets.closeSubmenu(.arrange)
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

#Preview("Gamepad with the touchpad", traits: .landscapeLeft) {
    let facts = FactsPreview.playing(.gamepad, emulateAs: .dualSense)
    PlayCoverBody(state: playCoverState(facts: facts, screen: .gamepad, window: PreviewWindow.phoneOnItsSide), actions: .preview)
        .environment(\.colorScheme, .dark)
}
