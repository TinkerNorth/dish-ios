// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// C4, the mouse (Protocol v5 slot-less MSG_POINTER 0x0016 + UIPI persistent
/// ErrorBanner on MSG_POINTER_REFUSED 0x0017): proportional side-by-side column
/// in landscape, or stacked buttons beneath `MovePad` on portrait and narrow
/// Split View (`width < height || width < 480`, D-80).
struct MouseCover<LivePill: View>: View {
    let state: PlayCoverState
    let actions: PlayActions
    @ViewBuilder let livePill: (CGFloat) -> LivePill

    private var words: MouseCoverState {
        state.mouse
    }

    private var isOverlay: Bool {
        state.picture != nil
    }

    var body: some View {
        VStack(spacing: DishSpace.s6) {
            if state.picture == nil {
                PlayTopBar(
                    state: state,
                    actions: actions,
                    buttonSize: state.pad.metrics.roundButton,
                    pill: { livePill(state.pad.metrics.roundButton) },
                    leading: { PlayEyebrow(symbol: words.symbol, title: words.eyebrow) },
                    trailing: { EmptyView() }
                )
            }
            if let refusedTitle = words.pointerRefusedTitle {
                ErrorBanner(tone: .warning, title: refusedTitle, detail: words.pointerRefusedDetail)
            }
            controlsArea
        }
        .padding(.vertical, DishSpace.s6)
        .opacity(state.overlayOpacity)
    }

    @ViewBuilder private var controlsArea: some View {
        switch state.mouseLayout {
        case let .sideBySide(columnWidth):
            HStack(spacing: DishSpace.s8) {
                VStack(spacing: DishSpace.s6) {
                    leftButton
                    scrollStrip
                    rightButton
                }
                .frame(width: columnWidth)
                movePad
            }
        case let .stacked(buttonHeight):
            VStack(spacing: DishSpace.s6) {
                movePad
                HStack(spacing: DishSpace.s4) {
                    leftButton
                    scrollStrip
                    rightButton
                }
                .frame(height: buttonHeight)
            }
        }
    }

    private var leftButton: some View {
        HoldPanel(title: words.left, overlay: isOverlay) { actions.touch(.leftButton(held: $0)) }
    }

    private var scrollStrip: some View {
        ScrollStrip(title: words.scroll, upSymbol: PlaySymbol.scrollUp, downSymbol: PlaySymbol.scrollDown, overlay: isOverlay) {
            actions.touch(.scroll(points: Float($0)))
        }
    }

    private var rightButton: some View {
        HoldPanel(title: words.right, overlay: isOverlay) { actions.touch(.rightButton(held: $0)) }
    }

    private var movePad: some View {
        MovePad(hint: words.hint, overlay: isOverlay) { actions.touch(fingerMove(0, $0)) }
    }
}

extension MouseCover where LivePill == StaticPlayPill {
    init(state: PlayCoverState, actions: PlayActions) {
        self.init(state: state, actions: actions) { buttonSize in
            StaticPlayPill(pill: state.pill, buttonSize: buttonSize)
        }
    }
}

#Preview("Mouse", traits: .landscapeLeft) {
    MouseCover(
        state: playCoverState(facts: FactsPreview.playing(.mouse), screen: .mouse, window: PreviewWindow.phoneOnItsSide),
        actions: .preview
    )
    .padding(.horizontal, DishSpace.page)
    .background(DishTheme.background)
    .environment(\.colorScheme, .dark)
}
