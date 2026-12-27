// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation

struct MoonlightActionState: Equatable, Identifiable {
    let kind: MoonlightRowAction
    let title: String
    let enabled: Bool

    var id: String {
        title
    }
}

/// The app a host's session starts, once a probe has listed them: Auto (the
/// first the host lists) or the pick, shared by every pad on the host.
struct AppPickerState: Equatable {
    let label: String
    let options: [AppOption]
    let selection: String
    let note: String?
}

struct AppOption: Equatable, Identifiable {
    let id: String
    let title: String
}

/// The PIN the dish minted, shown in the host's row for the user to type
/// into the host's own page while the exchange waits on it.
struct MoonlightPinCardState: Equatable {
    let title: String
    let cells: [String]
    let prompt: String
    let waiting: String
    let cancel: String
    let newCode: String
}

/// The row's buttons, each worded for its host; none runs while a pairing is in flight.
func moonlightActions(
    _ summary: ConnectionSummary,
    phase: MoonlightSessionPhase?,
    host: String,
    enabled: Bool,
    words: L10n = .app
) -> [MoonlightActionState] {
    moonlightRowActions(summary, phase: phase).map { action in
        MoonlightActionState(kind: action, title: moonlightActionText(action, host: host, words: words), enabled: enabled)
    }
}

/// Auto first, then each listed app by its title, its id when it has none.
func appPicker(_ hostId: String, host: String, facts: MoonlightFacts, words: L10n = .app) -> AppPickerState? {
    guard let apps = facts.apps[hostId], !apps.isEmpty else { return nil }
    let picked = facts.pickedApps[hostId] ?? ""
    let listed = apps.map { AppOption(id: $0.id, title: $0.title.isEmpty ? $0.id : $0.title) }
    return AppPickerState(
        label: words.moonlightApp,
        options: [AppOption(id: "", title: words.moonlightAuto)] + listed,
        selection: picked,
        note: picked.isEmpty ? words.withoutAPick(host) : nil
    )
}

func pinCard(on hostId: String, _ prompt: MoonlightPinPrompt?, words: L10n = .app) -> MoonlightPinCardState? {
    guard let prompt, prompt.host.id == hostId else { return nil }
    let host = moonlightHostTitle(prompt.host)
    return MoonlightPinCardState(
        title: words.pairWithHost(host),
        cells: prompt.pin.map(String.init),
        prompt: words.typePinInto(prompt.pin, host),
        waiting: words.waitingForTheHostToAcceptThePin,
        cancel: words.moonlightCancel,
        newCode: words.moonlightNewCode
    )
}
