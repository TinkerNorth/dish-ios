// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// What a sheet shows: the tabs and the setup cover each present the one
/// the navigation holds, through this switch (`NAV-IOS-9`).
struct ShellSheet: View {
    let sheet: Sheet

    var body: some View {
        content.dimLayer()
    }

    @ViewBuilder private var content: some View {
        switch sheet {
        case let .pair(serverId): PairSheet(serverId: serverId)
        case .addByAddress: AddByAddressSheet()
        case let .addByAddressPrefilled(prefill): AddByAddressSheet(prefill: prefill)
        case .lightningAdapter: LightningAdapterSheet()
        case let .gameDetail(pcId, appId): GameDetailSheet(pcId: pcId, appId: appId)
        case let .playDestination(pcId): PlayDestinationSheet(pcId: pcId)
        case let .castRemote(pcId): CastCompanionRemoteSheet(pcId: pcId)
        case let .multiStreamJoin(pcId, appId): MultiStreamJoinSheet(pcId: pcId, appId: appId)
        case let .streamRoster(pcId): ShellRosterSheet(pcId: pcId)
        case let .pairRelay(payload): CompanionPairRelaySheet(payload: payload)
        case let .pcQuickSettings(pcId): ShellPcQuickSettingsSheet(pcId: pcId)
        case .globalQuickSettings: ShellGlobalQuickSettingsSheet()
        case .sessionControls: ShellSessionControlsSheet()
        case .padArrange: ShellPadArrangeSheet()
        }
    }
}

private struct ShellRosterSheet: View {
    let pcId: String

    @Environment(PlaySessionStore.self) private var playStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let facts = playStore.multiStreamFacts(for: pcId)
        StreamRosterSheet(
            state: streamRosterSheetState(facts: facts),
            switchDisplay: { playStore.performMultiStream(.switchMultiStreamDisplay($0), on: pcId) },
            updatePolicy: { streamId, policy in
                playStore.performMultiStream(.updateStreamInputPolicy(policy, streamId: streamId), on: pcId)
            },
            kickViewer: { playStore.performMultiStream(.stopPeerStream($0), on: pcId) },
            togglePanicMute: { playStore.performMultiStream(.setRosterPanicMute(!facts.panicMuted), on: pcId) },
            onRefresh: { playStore.performMultiStream(.refreshStreamsRoster, on: pcId) },
            dismiss: { navigation.send(.closeSheet) }
        )
    }
}

private struct ShellPcQuickSettingsSheet: View {
    let pcId: String

    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let stream = settingsStore.pcStreamSettingsFacts(for: pcId)
        let state = pcQuickSettingsSheetState(
            pcId: pcId,
            paired: connectionsStore.pairedConnectionsWithoutLatency,
            current: stream.current,
            display: stream.display,
            capabilities: stream.capabilityGate,
            sparseOverrides: stream.sparse,
            inherited: stream.inherited
        )
        StreamQuickSettingsSheet(
            state: state,
            update: { settingsStore.updateQuickSettings(for: pcId, $0) },
            reset: { settingsStore.resetQuickSettings(for: pcId) },
            dismiss: { navigation.send(.closeSheet) }
        )
    }
}

private struct ShellGlobalQuickSettingsSheet: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let state = streamQuickSettingsState(
            current: settingsStore.globalStreamDefaults,
            display: settingsStore.displayMetrics,
            isSatellite: true
        )
        StreamQuickSettingsSheet(
            state: state,
            update: settingsStore.updateGlobalStreamSettings,
            reset: settingsStore.resetGlobalStreamSettings,
            dismiss: { navigation.send(.closeSheet) }
        )
    }
}

private struct ShellSessionControlsSheet: View {
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(PlaySessionStore.self) private var playStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let session = connectionsStore.sessionFacts
        let state = sessionBarState(sessions: session.sessions, lowPower: session.lowPower)
        if let state {
            SessionControlsSheet(
                state: state,
                dim: {
                    navigation.send(.closeSheet)
                    navigation.send(.dim)
                },
                reconnect: connectionsStore.reconnectAllFailed,
                reconnectSession: connectionsStore.reconnectSession,
                openMouse: { connectionId in
                    navigation.send(.closeSheet)
                    playStore.openMouse(for: connectionId)
                    navigation.send(.openPlay(.mouse))
                }
            )
            .presentationDetents([.medium])
        }
    }
}

private struct ShellPadArrangeSheet: View {
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window

    var body: some View {
        let orientation: PadArrangeOrientation = window.isCompactHeight ? .landscape : .upright
        let arrangeState = onScreenPadArrangeState(preferences: controllersStore.onScreenPadPreferences, orientation: orientation)
        PadArrangeView(
            state: arrangeState,
            selectSkin: controllersStore.setPadSkin,
            updateCluster: { cluster, layout in
                controllersStore.updatePadCluster(
                    skin: arrangeState.skin,
                    orientation: arrangeState.orientation,
                    cluster: cluster,
                    offsetX: layout.offsetX,
                    offsetY: layout.offsetY,
                    scale: layout.scale,
                    visible: layout.visible
                )
            },
            reset: { controllersStore.resetPadArrange(skin: arrangeState.skin, orientation: arrangeState.orientation) },
            done: { navigation.send(.closeSheet) }
        )
    }
}

extension Sheet: Identifiable {
    var id: Sheet {
        self
    }
}
