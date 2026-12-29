// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// The touchpad, its glyph at the top: a plain surface for one or two
/// fingers, and its two click zones under it, as Android's touchpad screen
/// has them.
struct TouchpadCover<LivePill: View>: View {
    let state: PlayCoverState
    let actions: PlayActions
    @ViewBuilder let livePill: (CGFloat) -> LivePill

    private var words: TouchpadCoverState {
        state.touchpad
    }

    private var isOverlay: Bool {
        state.picture != nil
    }

    var body: some View {
        VStack(spacing: DishSpace.s8) {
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
            TwoFingerSurface(hint: words.hint, overlay: isOverlay) { actions.touch(fingerMove($0, $1)) }
            HStack(spacing: DishSpace.s8) {
                HoldPanel(title: words.click, overlay: isOverlay) { actions.touch(.clickZone(.left, held: $0)) }
                HoldPanel(title: words.click, overlay: isOverlay) { actions.touch(.clickZone(.right, held: $0)) }
            }
            .frame(height: state.pad.metrics.clickZone)
        }
        .padding(.vertical, DishSpace.s6)
        .opacity(state.overlayOpacity)
    }
}

extension TouchpadCover where LivePill == StaticPlayPill {
    init(state: PlayCoverState, actions: PlayActions) {
        self.init(state: state, actions: actions) { buttonSize in
            StaticPlayPill(pill: state.pill, buttonSize: buttonSize)
        }
    }
}

#Preview("Touchpad", traits: .landscapeLeft) {
    let state = playCoverState(facts: FactsPreview.playing(.touchpad), screen: .touchpad, window: PreviewWindow.phoneOnItsSide)
    TouchpadCover(state: state, actions: .preview)
        .padding(.horizontal, DishSpace.page)
        .background(DishTheme.background)
        .environment(\.colorScheme, .dark)
}

#Preview("Touchpad, iPad on its side", traits: .landscapeLeft) {
    let state = playCoverState(facts: FactsPreview.playing(.touchpad), screen: .touchpad, window: PreviewWindow.iPadOnItsSide)
    PlayCoverBody(state: state, actions: .preview)
        .environment(\.colorScheme, .dark)
}
