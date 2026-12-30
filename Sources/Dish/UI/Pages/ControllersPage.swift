// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// The Controllers tab (D-62, D-63): fluid `ControllerCardView` cards, Add a
/// controller below, and the Lightning adapter note when applicable. Support
/// Dish is NEVER on this toolbar (it sits LAST in Settings › About and Support Dish).
struct ControllersPage: View {
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(PlaySessionStore.self) private var playStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window

    var body: some View {
        let layout = tabLayout(.controllers, window: window)
        ControllersPageBody(
            state: controllersPageState(
                controllers: controllersStore.controllersFacts.controllers,
                apply: controllersStore.controllersFacts.apply,
                paired: connectionsStore.pairedConnectionsWithoutLatency,
                port: controllersStore.controllersFacts.port
            ),
            layout: layout,
            pageInset: tabPageInset(layout: layout, window: window),
            titleDisplayMode: rootTitleDisplayMode(compactHeight: window.isCompactHeight),
            selection: listSelection(navigation.listSelection(of: .controllers), layout: layout),
            scrollToTopToken: navigation.scrollToTopToken(for: .controllers),
            add: addController,
            open: open,
            act: act,
            more: whatYouNeed
        )
    }

    private func whatYouNeed() {
        navigation.send(.openSheet(.lightningAdapter))
    }

    private func open(_ page: Page) {
        navigation.send(.show(page, in: .controllers))
    }

    private func act(_ action: ControllerAction) {
        ControllerActionRouter(
            controllersStore: controllersStore,
            connectionsStore: connectionsStore,
            playStore: playStore,
            navigation: navigation,
            openRoot: open
        ).perform(action)
    }

    private func addController() {
        navigation.send(.openSetup(.addController))
    }
}

/// The page over its state, so a preview can draw every content state.
struct ControllersPageBody: View {
    let state: ControllersPageState
    var layout = TabLayout.stack
    var pageInset: CGFloat = DishSpace.page
    var titleDisplayMode: NavigationBarItem.TitleDisplayMode = .large
    var selection: Binding<Page?>?
    var scrollToTopToken = 0

    private var shown: Page? {
        selection?.wrappedValue
    }

    let add: @MainActor () -> Void
    let open: @MainActor (Page) -> Void
    let act: @MainActor (ControllerAction) -> Void
    var more: @MainActor () -> Void = {}

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DishSpace.cardGap) {
                    if let empty = state.emptyCard {
                        EmptyControllerCardView(state: empty, add: add)
                            .equatable()
                    } else {
                        ForEach(state.cards) { card in
                            ControllerCardView(
                                state: card,
                                selected: isCardSelected(card.page, shown: shown),
                                showsDisclosure: layout == .stack,
                                open: open,
                                act: act
                            )
                            .equatable()
                        }
                    }
                    if let adapter = state.adapter {
                        AdapterNoteRow(state: adapter, more: more)
                            .padding(DishSpace.cardInset)
                            .background(
                                RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous).fill(DishTheme.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
                            )
                    }
                    AddControllerButton(title: state.addTitle, hint: state.addHint, tipKitHint: state.hints.add, action: add)
                        .padding(.top, DishSpace.s4)
                }
                .padding(pageInset)
                .frame(maxWidth: DishSize.contentMaxReading)
                .frame(maxWidth: .infinity)
                .background(alignment: .top) { ScrollTopAnchorView() }
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .onChange(of: scrollToTopToken) { _, _ in
                withAnimation { proxy.scrollTo(ScrollTopAnchor.top, anchor: .top) }
            }
        }
        .background(DishTheme.background)
        .navigationTitle(state.title)
        .navigationBarTitleDisplayMode(titleDisplayMode)
    }
}

/// Add a controller: a full-width capsule on the dim surface, the accent
/// label with a plus, the hint under it, and TipKit's hint beside it.
struct AddControllerButton: View {
    let title: String
    let hint: String
    let tipKitHint: HintState
    let action: () -> Void

    var body: some View {
        VStack(spacing: DishSpace.s5) {
            Button(action: action) {
                Label(title, systemImage: "plus")
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DishSpace.s8)
                    .background(Capsule().fill(DishTheme.surfaceDim))
            }
            .buttonStyle(.capsule)
            .hint(tipKitHint)
            Text(hint).font(DishFont.detail).foregroundStyle(DishTheme.muted)
        }
    }
}

#Preview("Controllers") {
    let living = DestinationFact(name: "Living Room PC", health: .online)
    let controllers = [
        ControllerFact(id: "1", name: "DualSense", link: .usbC, batteryPercent: 84, destination: living),
        ControllerFact(id: "2", name: "Xbox Wireless Controller", link: .bluetooth, batteryPercent: 41, destination: living),
        ControllerFact(id: "3", name: "On-screen gamepad", link: .onScreen, batteryPercent: nil, destination: living)
    ]
    NavigationStack {
        ControllersPageBody(state: controllersPageState(controllers: controllers), add: {}, open: { _ in }, act: { _ in })
    }
}

#Preview("Empty") {
    NavigationStack {
        ControllersPageBody(state: controllersPageState(controllers: []), add: {}, open: { _ in }, act: { _ in })
    }
}
