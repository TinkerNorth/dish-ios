// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// iPadOS 26 menu bar commands and hardware keyboard shortcuts (`A2`).
/// All labels come from `L10n` (zero hardcoded English literals), and every
/// action respects `N-14` dirty guards and the `D-67`/`D-83.1` Local Network primer.
@MainActor
struct DishCommands: Commands {
    let connectionsStore: ConnectionsStore
    let controllersStore: ControllersStore
    let navigation: NavigationStore
    var isSplitTab = false
    var words: L10n = .app

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(words.settings) { navigation.send(.select(.settings)) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(coverBlocksTabCommands)
        }
        CommandGroup(replacing: .newItem) {
            Button(words.addAController) { navigation.send(.openSetup(.addController)) }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(coverBlocksTabCommands)
            Button(words.customConnection) { navigation.send(.openSheet(.addByAddress)) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(sheetHost(navigation.state) == nil)
            Divider()
            Button(words.scanAgain) { connectionsStore.startScan() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(coverBlocksTabCommands || !connectionsStore.canScanLocalNetwork)
        }
        CommandMenu(words.navigate) {
            Button(words.home) { navigation.send(.select(.home)) }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(coverBlocksTabCommands)
            Button(words.controllers) { navigation.send(.select(.controllers)) }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(coverBlocksTabCommands)
            Button(words.connections) { navigation.send(.select(.connections)) }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(coverBlocksTabCommands)
            Button(words.settings) { navigation.send(.select(.settings)) }
                .keyboardShortcut("4", modifiers: .command)
                .disabled(coverBlocksTabCommands)
            Divider()
            Button(words.back, action: goBack)
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!canGoBack)
        }
        CommandMenu(words.session) {
            Button(words.dimTheScreen) { navigation.send(.dim) }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(!dimAllowed(navigation.state))
            if connectionsStore.hasTroubledSession {
                Button(words.reconnect) { connectionsStore.reconnectAllFailed() }
            }
        }
    }

    private var coverBlocksTabCommands: Bool {
        navigation.state.cover != nil
    }

    private var canGoBack: Bool {
        dishCommandsCanGoBack(
            state: navigation.state,
            setupCanGoBack: controllersStore.setup?.canGoBack ?? false,
            isSplitTab: isSplitTab
        )
    }

    private func goBack() {
        if case .setup = navigation.state.cover {
            controllersStore.setupBack()
        } else {
            navigation.send(.pop)
        }
    }
}

/// Pure back-command eligibility (`NAV-IOS-10`): disabled over PlayCover and
/// at the root of an iPad split detail column, routed to Setup back during Setup.
func dishCommandsCanGoBack(
    state: NavigationState,
    setupCanGoBack: Bool,
    isSplitTab: Bool = false
) -> Bool {
    guard state.sheet == nil else { return false }
    switch state.cover {
    case .play:
        return false
    case .setup:
        return setupCanGoBack
    case nil:
        let depth = state.path(of: state.tab).count
        return isSplitTab ? depth > 1 : depth > 0
    }
}
