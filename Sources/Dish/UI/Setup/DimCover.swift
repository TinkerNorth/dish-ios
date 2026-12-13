// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// The dim over whatever is on screen: the tabs, a cover or a sheet each lay
/// it over their own content, since a presented view sits above its
/// presenter's layers.
struct DimLayer: ViewModifier {
    @Environment(NavigationStore.self) private var navigation

    func body(content: Content) -> some View {
        content.overlay {
            if navigation.state.dimmed {
                DimCover()
            }
        }
    }
}

extension View {
    /// The low-power dim over this presentation while it is up.
    func dimLayer() -> some View {
        modifier(DimLayer())
    }
}

/// C5, the burn-in-safe OLED low-power dim (D-73): true `#000000` canvas,
/// warm `#8F8A80` foreground (`DishTheme.dimText`), zero cyan chrome,
/// Halton(2, 3) drift every 2000 ms, and 10 s wake-hint fade-out.
struct DimCover: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        DimCoverBody(
            state: dimCoverState(
                session: model.sessionFacts.session,
                controllers: model.controllersFacts.controllers,
                now: model.connectionsFacts.now,
                drift: model.sessionFacts.dimDrift
            ),
            wake: wake
        )
        .onAppear { model.pageAppeared(.dim) }
        .onDisappear { model.pageDisappeared(.dim) }
    }

    private func wake() {
        navigation.send(.wake)
    }
}

/// The dim over its state, so a preview can draw it with and without a session.
struct DimCoverBody: View {
    let state: DimCoverState
    let wake: () -> Void

    var body: some View {
        ZStack {
            DishTheme.dimBackground
                .ignoresSafeArea()
                .onTapGesture(perform: wake)
            VStack(spacing: DishSpace.s6) {
                Spacer()
                SectionEyebrow(title: state.eyebrow, color: DishTheme.dimText)
                Text(state.clock)
                    .font(DishFont.dimClock)
                    .monospacedDigit()
                    .foregroundStyle(DishTheme.dimText)
                if let card = state.card {
                    DimSessionCard(state: card)
                        .padding(.top, DishSpace.s12)
                }
                Spacer()
                VStack(spacing: DishSpace.s3) {
                    SectionEyebrow(title: state.wake, color: DishTheme.dimText)
                    Text(state.footnote)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.dimText)
                        .multilineTextAlignment(.center)
                }
                .opacity(state.wakeHintOpacity)
            }
            .offset(x: state.driftX, y: state.driftY)
            .animation(DishMotion.pressOut, value: state.driftX)
            .padding(.horizontal, DishSpace.page)
            .padding(.bottom, DishSpace.s8)
            .allowsHitTesting(false)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.wake)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, wake)
    }
}

/// The PC streaming on, its session line, and each bound pad's level — strictly
/// OLED warm monochrome with zero cyan borders or accents (D-73).
private struct DimSessionCard: View {
    let state: DimCardState

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            HStack(spacing: DishSpace.s4) {
                StatusDot(color: state.dot)
                Text(state.pcName).font(DishFont.mono).foregroundStyle(DishTheme.dimText)
            }
            Text(state.line).font(DishFont.monoDetail).foregroundStyle(state.lineColor)
            if !state.pads.isEmpty {
                ForEach(state.pads) { pad in
                    HStack {
                        Text(pad.name)
                        Spacer()
                        Text(pad.battery).monospacedDigit()
                    }
                    .font(DishFont.monoDetail)
                    .foregroundStyle(DishTheme.dimText)
                }
            }
        }
        .padding(DishSpace.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DishSize.dimCardCorner).fill(DishTheme.dimCard))
    }
}

#Preview("Streaming") {
    DimCoverBody(state: dimCoverState(facts: FactsPreview.facts()), wake: {})
}

#Preview("No session") {
    DimCoverBody(state: dimCoverState(facts: FactsPreview.facts(session: nil)), wake: {})
}
