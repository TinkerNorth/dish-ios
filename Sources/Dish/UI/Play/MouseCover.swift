// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// C4, the mouse (Protocol v5 slot-less MSG_POINTER 0x0016 + UIPI persistent
/// ErrorBanner on MSG_POINTER_REFUSED 0x0017): Left, Scroll and Right down
/// the left, move pad filling the rest.
struct MouseCover: View {
    let state: PlayCoverState
    let actions: PlayActions

    private var words: MouseCoverState {
        state.mouse
    }

    var body: some View {
        VStack(spacing: DishSpace.s6) {
            PlayTopBar(state: state, actions: actions) {
                PlayEyebrow(symbol: words.symbol, title: words.eyebrow)
            } trailing: {
                EmptyView()
            }
            if let refusedTitle = words.pointerRefusedTitle {
                ErrorBanner(tone: .warning, title: refusedTitle, detail: words.pointerRefusedDetail)
            }
            HStack(spacing: DishSpace.s12) {
                VStack(spacing: DishSpace.s8) {
                    HoldPanel(title: words.left) { actions.touch(.leftButton(held: $0)) }
                    ScrollStrip(title: words.scroll, upSymbol: PlaySymbol.scrollUp, downSymbol: PlaySymbol.scrollDown) {
                        actions.touch(.scroll(points: Float($0)))
                    }
                    HoldPanel(title: words.right) { actions.touch(.rightButton(held: $0)) }
                }
                .frame(width: DishSize.mouseColumn)
                MovePad(hint: words.hint) { actions.touch(fingerMove(0, $0)) }
            }
        }
        .padding(.vertical, DishSpace.s6)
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
