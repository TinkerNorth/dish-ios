// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Round-3 navigation reducer helpers (`NAV-IOS-8`, `NAV-IOS-12`, `NAV-IOS-13`)
/// and sheet/connection transitions extracted from `NavigationMachine.swift`.
func tabSwitched(_ state: NavigationState, _ tab: Tab) -> NavigationStep {
    var next = state
    next.tab = tab
    return NavigationStep(state: next, effects: [])
}

func connectionIdRebound(_ state: NavigationState, from oldId: String, to newId: String) -> NavigationStep {
    guard oldId != newId else { return NavigationStep(state: state, effects: []) }
    var next = state
    for tab in Tab.allCases {
        let updated = state.path(of: tab).map { page -> Page in
            switch page {
            case let .pcDetail(id) where id == oldId:
                .pcDetail(id: newId)
            case let .gameLibrary(pcId) where pcId == oldId:
                .gameLibrary(pcId: newId)
            case let .editBinding(controllerId, preselected) where preselected == oldId:
                .editBinding(controllerId: controllerId, preselectedPcId: newId)
            default:
                page
            }
        }
        if !updated.isEmpty || state.paths[tab] != nil {
            next.paths[tab] = updated
        }
    }
    return NavigationStep(state: next, effects: [])
}

func controllerPagesRemoved(_ state: NavigationState, id: String) -> NavigationStep {
    var next = state
    for tab in Tab.allCases {
        let filtered = state.path(of: tab).filter { page in
            switch page {
            case let .controller(slotId), let .deadZones(slotId), let .bench(slotId):
                slotId != id
            case let .editBinding(controllerId, _):
                controllerId != id
            default:
                true
            }
        }
        if state.paths[tab] != nil {
            next.paths[tab] = filtered
        }
    }
    return NavigationStep(state: next, effects: [])
}

func connectionPagesRemoved(_ state: NavigationState, id: String) -> NavigationStep {
    var next = state
    for tab in Tab.allCases {
        let filtered = state.path(of: tab).filter { page in
            switch page {
            case let .pcDetail(pcId), let .gameLibrary(pcId):
                pcId != id
            default:
                true
            }
        }
        if state.paths[tab] != nil {
            next.paths[tab] = filtered
        }
    }
    return NavigationStep(state: next, effects: [])
}

/// Custom connection succeeded for an already-paired host; drops `.addByAddress` without disturbing any other sheet.
func addByAddressDismissed(_ state: NavigationState) -> NavigationStep {
    switch state.sheet {
    case .addByAddress, .addByAddressPrefilled:
        var next = state
        next.sheet = nil
        return NavigationStep(state: next, effects: [])
    case .pair, .lightningAdapter, .gameDetail, .playDestination, .castRemote,
         .multiStreamJoin, .streamRoster, .pairRelay, .pcQuickSettings,
         .globalQuickSettings, .sessionControls, .padArrange, nil:
        return NavigationStep(state: state, effects: [])
    }
}

func cancelled(_ sheet: Sheet?) -> [NavigationEffect] {
    switch sheet {
    case let .pair(serverId): [.cancelPairing(serverId: serverId)]
    case .addByAddress, .addByAddressPrefilled: [.cancelCustomConnection]
    case .lightningAdapter, .gameDetail, .playDestination, .castRemote, .multiStreamJoin,
         .streamRoster, .pairRelay, .pcQuickSettings, .globalQuickSettings,
         .sessionControls, .padArrange, nil: []
    }
}

/// The model's card opened: the pair sheet shows it, in place of an address
/// sheet whose PC asked for a PIN. The card closed, paired or cancelled in
/// the model: the pair sheet lowers with nothing left to cancel.
func pairingChanged(_ state: NavigationState, _ serverId: String?) -> NavigationStep {
    var next = state
    switch serverId {
    case let serverId?: next.sheet = pairSheetRaised(state, serverId: serverId)
    case nil: next.sheet = pairSheetLowered(state.sheet)
    }
    return NavigationStep(state: next, effects: [])
}

private func pairSheetRaised(_ state: NavigationState, serverId: String) -> Sheet? {
    sheetHost(state) == nil ? state.sheet : .pair(serverId: serverId)
}

private func pairSheetLowered(_ sheet: Sheet?) -> Sheet? {
    switch sheet {
    case .pair: nil
    case .addByAddress, .addByAddressPrefilled, .lightningAdapter, .gameDetail,
         .playDestination, .castRemote, .multiStreamJoin, .streamRoster, .pairRelay,
         .pcQuickSettings, .globalQuickSettings, .sessionControls, .padArrange, nil: sheet
    }
}

/// An intent's Connect to PC: the model reaches for the PC, and while the
/// tabs are on screen the PC's page shows alone on Connections, the dim
/// lifting and a sheet going. Under play or setup nothing moves.
func connectedTo(_ state: NavigationState, _ id: String) -> NavigationStep {
    let reach = NavigationEffect.connect(id: id)
    switch state.cover {
    case .setup, .play: return NavigationStep(state: state, effects: [reach])
    case nil: return pcPageShown(state, id, then: reach)
    }
}

/// The PC's page alone on Connections, the dim lifted and any unrelated sheet
/// dropped. An active `.pair` sheet for this exact PC stays raised so navigating
/// to `PcDetailPage` never tears down the user's visible 4-digit pairing code.
private func pcPageShown(_ state: NavigationState, _ id: String, then reach: NavigationEffect) -> NavigationStep {
    if case let .pair(serverId) = state.sheet, serverId == id {
        var next = state
        next.cover = nil
        next.dimmed = false
        next.tab = .connections
        next.paths[.connections] = [.pcDetail(id: id)]
        return NavigationStep(state: next, effects: [reach])
    }
    let lowered = sheetDropped(state)
    var next = lowered.state
    next.cover = nil
    next.dimmed = false
    next.tab = .connections
    next.paths[.connections] = [.pcDetail(id: id)]
    return NavigationStep(state: next, effects: lowered.effects + [reach])
}
