// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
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

/// C5, the burn-in-safe OLED low-power dim (D-73, D-80): true `#000000` canvas,
/// warm `#8F8A80` foreground (`DishTheme.dimText`), zero cyan chrome,
/// Halton(2, 3) drift every 2000 ms, 10 s wake-hint fade-out, plural multi-PC
/// sessions, and compact landscape arrangement preventing 375–393 pt overflow.
struct DimCover: View {
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(DiagnosticsStore.self) private var diagnosticsStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window

    var body: some View {
        DimCoverBody(
            state: dimCoverState(
                sessions: connectionsStore.sessionFacts.sessions,
                controllers: controllersStore.controllersFacts.controllers,
                now: connectionsStore.clockNow,
                drift: connectionsStore.sessionFacts.dimDrift,
                compactHeight: window.isCompactHeight
            ),
            wake: wake
        )
        .onAppear { diagnosticsStore.pageAppeared(.dim) }
        .onDisappear { diagnosticsStore.pageDisappeared(.dim) }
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
            contentStack
                .offset(x: state.driftX, y: state.driftY)
                .animation(DishMotion.pressOut, value: state.driftX)
                .padding(.horizontal, DishSpace.page)
                .padding(.vertical, DishSpace.s6)
                .allowsHitTesting(false)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.wake)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, wake)
    }

    @ViewBuilder private var contentStack: some View {
        if state.compactHeight {
            compactBody
        } else {
            standardBody
        }
    }

    private var standardBody: some View {
        VStack(spacing: DishSpace.s6) {
            Spacer()
            clockBlock
            if let card = state.card {
                DimSessionCard(state: card, compact: false)
                    .padding(.top, DishSpace.s12)
            }
            Spacer()
            wakeHintBlock
        }
    }

    private var compactBody: some View {
        VStack(spacing: DishSpace.s4) {
            Spacer(minLength: DishSpace.s2)
            HStack(alignment: .center, spacing: DishSpace.s12) {
                clockBlock
                if let card = state.card {
                    DimSessionCard(state: card, compact: true)
                }
            }
            Spacer(minLength: DishSpace.s2)
            wakeHintBlock
        }
    }

    private var clockBlock: some View {
        VStack(spacing: DishSpace.s4) {
            SectionEyebrow(title: state.eyebrow, color: DishTheme.dimText)
            Text(state.clock)
                .font(DishFont.dimClock)
                .monospacedDigit()
                .foregroundStyle(DishTheme.dimText)
        }
    }

    private var wakeHintBlock: some View {
        VStack(spacing: DishSpace.s2) {
            SectionEyebrow(title: state.wake, color: DishTheme.dimText)
            Text(state.footnote)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.dimText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .opacity(state.wakeHintOpacity)
    }
}

/// The PC(s) streaming on, session summary, and each bound pad's level — strictly
/// OLED warm monochrome with zero cyan borders or accents (D-73), capped at `440 pt`.
private struct DimSessionCard: View {
    let state: DimCardState
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            HStack(spacing: DishSpace.s4) {
                StatusDot(color: state.dot)
                Text(state.pcName)
                    .font(DishFont.mono)
                    .foregroundStyle(DishTheme.dimText)
                    .lineLimit(1)
            }
            Text(state.line)
                .font(DishFont.monoDetail)
                .foregroundStyle(state.lineColor)
                .lineLimit(2)
            if !state.pads.isEmpty {
                ForEach(state.pads) { pad in
                    HStack {
                        Text(pad.name).lineLimit(1)
                        Spacer()
                        Text(pad.battery).monospacedDigit()
                    }
                    .font(DishFont.monoDetail)
                    .foregroundStyle(DishTheme.dimText)
                }
            }
        }
        .padding(compact ? DishSpace.s6 : DishSpace.s8)
        .frame(maxWidth: DishSize.dimCardMaxWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DishSize.dimCardCorner).fill(DishTheme.dimCard))
    }
}

#Preview("Streaming") {
    DimCoverBody(state: dimCoverState(facts: FactsPreview.facts()), wake: {})
}

#Preview("Landscape compact", traits: .landscapeLeft) {
    DimCoverBody(state: dimCoverState(facts: FactsPreview.facts(), compactHeight: true), wake: {})
}
