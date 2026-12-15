// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// iPadOS 26 menu bar commands and hardware keyboard shortcuts (`A2`).
/// All labels come from `L10n` (zero hardcoded English literals), and every
/// action respects `N-14` dirty guards and the `D-67`/`D-83.1` Local Network primer.
@MainActor
struct DishCommands: Commands {
    let model: AppModel
    let navigation: NavigationStore
    var words: L10n = .app

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(words.settings) { navigation.send(.select(.settings)) }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button(words.addAController) { navigation.send(.openSetup(.addController)) }
                .keyboardShortcut("n", modifiers: .command)
            Button(words.customConnection) { navigation.send(.openSheet(.addByAddress)) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(sheetHost(navigation.state) == nil)
            Divider()
            Button(words.scanAgain) { model.startScan() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!canScan)
        }
        CommandMenu(words.navigate) {
            Button(words.home) { navigation.send(.select(.home)) }
                .keyboardShortcut("1", modifiers: .command)
            Button(words.controllers) { navigation.send(.select(.controllers)) }
                .keyboardShortcut("2", modifiers: .command)
            Button(words.connections) { navigation.send(.select(.connections)) }
                .keyboardShortcut("3", modifiers: .command)
            Button(words.settings) { navigation.send(.select(.settings)) }
                .keyboardShortcut("4", modifiers: .command)
            Divider()
            Button(words.back) { navigation.send(.pop) }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!canGoBack)
        }
        CommandMenu(words.session) {
            Button(words.dimTheScreen) { navigation.send(.dim) }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(!dimAllowed(navigation.state))
            if model.hasTroubledSession {
                Button(words.reconnect) { model.reconnectAllFailed() }
            }
        }
    }

    private var canScan: Bool {
        let connections = model.connectionsFacts
        return connections.localNetworkPrimed && connections.localNetwork != .denied
    }

    private var canGoBack: Bool {
        let state = navigation.state
        return state.cover == nil && state.sheet == nil && !state.path(of: state.tab).isEmpty
    }
}
