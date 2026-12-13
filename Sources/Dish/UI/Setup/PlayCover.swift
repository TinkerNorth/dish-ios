// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// The play cover: gamepad (5 skins + PadArrange), touchpad, or Protocol v5
/// mouse, with link-loss guard overlay after the 5 s disconnect grace expires.
struct PlayCover: View {
    let screen: PlayScreen

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window

    var body: some View {
        let state = playCoverState(
            play: model.playFacts,
            session: model.sessionFacts.session,
            lowPower: model.sessionFacts.lowPower,
            screen: screen,
            window: window
        )
        PlayCoverBody(
            state: state,
            actions: actions(skin: state.arrange.skin, orientation: state.arrange.orientation)
        )
        .dimLayer()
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
            reconnect: model.reconnectPlayTarget
        )
    }

    private func stop() {
        navigation.send(.closePlay)
        model.stopOnScreenGamepad()
    }
}

struct PlayCoverBody: View {
    let state: PlayCoverState
    let actions: PlayActions

    var body: some View {
        ZStack {
            screen
                .padding(.horizontal, DishSpace.page)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DishTheme.background.ignoresSafeArea())
            if let guardState = state.linkLostGuard {
                PlayLinkLostOverlay(state: guardState, reconnect: actions.reconnect, leave: actions.stop)
            }
        }
    }

    @ViewBuilder private var screen: some View {
        switch state.screen {
        case .gamepad:
            GamepadCover(state: state, actions: actions)
                .frame(maxHeight: state.pad.band)
                .frame(maxHeight: .infinity, alignment: .bottom)
        case .touchpad: TouchpadCover(state: state, actions: actions)
        case .mouse: MouseCover(state: state, actions: actions)
        }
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
