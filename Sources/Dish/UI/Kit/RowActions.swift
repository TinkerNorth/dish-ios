// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// One item inside a card's long-press context menu (`D-49`): its words in
/// sentence case, its SF Symbol, and whether it is destructive.
struct RowActionItem<Action: Hashable & Sendable>: Hashable, Identifiable {
    let action: Action
    let title: String
    let symbol: String
    let destructive: Bool

    var id: Action {
        action
    }
}

/// A card's long-press context menu grouped into `D-49`'s three semantic
/// sections: (1) `Open`, (2) state-available actions (hidden-never-dimmed),
/// and (3) destructive actions (`Unbind` / `Forget`).
struct RowActionsState<Action: Hashable & Sendable>: Hashable {
    let open: [RowActionItem<Action>]
    let actions: [RowActionItem<Action>]
    let destructive: [RowActionItem<Action>]

    init(
        open: [RowActionItem<Action>] = [],
        actions: [RowActionItem<Action>] = [],
        destructive: [RowActionItem<Action>] = []
    ) {
        self.open = open
        self.actions = actions
        self.destructive = destructive
    }

    var isEmpty: Bool {
        open.isEmpty && actions.isEmpty && destructive.isEmpty
    }

    static var none: Self {
        RowActionsState()
    }
}

/// Applies the card's 26 pt continuous context-menu preview corners and
/// 3-group `D-49` menu.
struct CardContextMenu<Action: Hashable & Sendable>: ViewModifier {
    let state: RowActionsState<Action>
    let perform: @MainActor (Action) -> Void

    func body(content: Content) -> some View {
        if state.isEmpty {
            content
        } else {
            content
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous))
                .contextMenu {
                    RowMenu(state: state, perform: perform)
                }
        }
    }
}

/// The 3-group long-press context menu (`D-49`).
struct RowMenu<Action: Hashable & Sendable>: View {
    let state: RowActionsState<Action>
    let perform: @MainActor (Action) -> Void

    var body: some View {
        if !state.open.isEmpty {
            Section {
                ForEach(state.open) { RowMenuButton(item: $0, perform: perform) }
            }
        }
        if !state.actions.isEmpty {
            Section {
                ForEach(state.actions) { RowMenuButton(item: $0, perform: perform) }
            }
        }
        if !state.destructive.isEmpty {
            Section {
                ForEach(state.destructive) { RowMenuButton(item: $0, perform: perform) }
            }
        }
    }
}

/// One action of the long-press menu; a destructive one is drawn as such.
private struct RowMenuButton<Action: Hashable & Sendable>: View {
    let item: RowActionItem<Action>
    let perform: @MainActor (Action) -> Void

    var body: some View {
        Button(role: item.destructive ? .destructive : nil) {
            perform(item.action)
        } label: {
            Label(item.title, systemImage: item.symbol)
        }
    }
}
