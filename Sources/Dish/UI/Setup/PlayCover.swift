// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import DishEngine
import SwiftUI

/// The play cover: live PC picture ground (D-91) plus optional touch layer
/// (none, gamepad with 5 skins + PadArrange, touchpad, or Protocol v5 mouse),
/// with auto-hiding Play pill over a picture and link-loss guard overlay.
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
            takePictureFrame: { model.takeLatestPictureFrameWithHdr() },
            onMeasure: { playSize = $0 },
            livePill: { PlayLivePillObserver(buttonSize: $0) }
        )
        .dimLayer()
        .onAppear { model.pageAppeared(.play) }
        .onDisappear { model.pageDisappeared(.play) }
        .onChange(of: voiceOverEnabled, initial: true) { _, active in
            model.setPictureVoiceOverActive(active)
        }
        .onChange(of: screen) { _, next in
            if next == .picture {
                model.notePictureSurfaceTouched()
            }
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
            closePictureApp: model.closeActivePictureApp,
            surfaceTouched: model.notePictureSurfaceTouched,
            setPicturePillMenuOpen: model.setPicturePillMenuOpen
        )
    }

    private func selectScreen(_ next: PlayScreen) {
        navigation.send(.openPlay(next))
    }

    private func stop() {
        navigation.send(.closePlay)
    }
}

/// Leaf observer isolating 1 Hz RTT, low-power countdown, and picture pill
/// status ticks strictly to `PlayPill` so 120 Hz play controls never re-evaluate.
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

struct PlayCoverBody<LivePill: View>: View {
    let state: PlayCoverState
    let actions: PlayActions
    var takePictureFrame: @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)? = { nil }
    var onMeasure: @MainActor (CGSize) -> Void = { _ in }
    @ViewBuilder let livePill: (CGFloat) -> LivePill

    @State private var arranging = false

    var body: some View {
        ZStack {
            groundLayer
            screen
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGSize.self, of: \.size) { onMeasure($0) }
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
                    takeLatestFrame: takePictureFrame,
                    maxFps: picture.maxFps,
                    isActive: true
                )
                .ignoresSafeArea()
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: actions.surfaceTouched)
        } else {
            state.ground.ignoresSafeArea()
        }
    }

    @ViewBuilder private var screen: some View {
        switch state.screen {
        case .picture:
            VStack {
                PlayTopBar(
                    state: state,
                    actions: actions,
                    buttonSize: state.pad.metrics.roundButton,
                    pill: { livePill(state.pad.metrics.roundButton) },
                    leading: { EmptyView() },
                    trailing: { EmptyView() }
                )
                .padding(.horizontal, DishSpace.page)
                .padding(.top, DishSpace.s6)
                Spacer()
            }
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
}

extension PlayCoverBody where LivePill == StaticPlayPill {
    init(state: PlayCoverState, actions: PlayActions, onMeasure: @escaping @MainActor (CGSize) -> Void = { _ in }) {
        self.init(
            state: state,
            actions: actions,
            takePictureFrame: { nil },
            onMeasure: onMeasure,
            livePill: { buttonSize in
                StaticPlayPill(pill: state.pill, buttonSize: buttonSize)
            }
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
