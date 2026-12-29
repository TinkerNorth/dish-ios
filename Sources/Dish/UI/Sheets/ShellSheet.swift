// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// What a sheet shows: the tabs and the setup cover each present the one
/// the navigation holds, through this switch (`NAV-IOS-9`).
struct ShellSheet: View {
    let sheet: Sheet

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window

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
        case let .streamRoster(pcId): rosterSheet(pcId: pcId)
        case let .pairRelay(payload): CompanionPairRelaySheet(payload: payload)
        case let .pcQuickSettings(pcId): pcQuickSettingsSheet(pcId: pcId)
        case .globalQuickSettings: globalQuickSettingsSheet
        case .sessionControls: sessionControlsSheet
        case .padArrange: padArrangeSheet
        }
    }

    private func rosterSheet(pcId: String) -> some View {
        let facts = model.multiStreamFacts(for: pcId)
        return StreamRosterSheet(
            state: streamRosterSheetState(facts: facts),
            switchDisplay: { model.switchMultiStreamDisplay($0, on: pcId) },
            updatePolicy: { streamId, policy in model.updateStreamInputPolicy(policy, streamId: streamId, on: pcId) },
            kickViewer: { model.stopPeerStream($0, on: pcId) },
            togglePanicMute: { model.setRosterPanicMute(!facts.panicMuted, on: pcId) },
            onRefresh: { model.refreshStreamsRoster(for: pcId) },
            dismiss: { navigation.send(.closeSheet) }
        )
    }

    private func pcQuickSettingsSheet(pcId: String) -> some View {
        let state = pcQuickSettingsSheetState(
            pcId: pcId,
            paired: model.pairedConnectionsWithoutLatency,
            current: model.quickSettings(for: pcId),
            display: model.displayMetrics,
            capabilities: model.streamCapabilityGate(for: pcId),
            sparseOverrides: model.perPcSparseSettings(for: pcId),
            inherited: model.globalStreamDefaults
        )
        return StreamQuickSettingsSheet(
            state: state,
            update: { model.updateQuickSettings(for: pcId, $0) },
            reset: { model.resetQuickSettings(for: pcId) },
            dismiss: { navigation.send(.closeSheet) }
        )
    }

    private var globalQuickSettingsSheet: some View {
        let state = streamQuickSettingsState(
            current: model.globalStreamDefaults,
            display: model.displayMetrics,
            isSatellite: true
        )
        return StreamQuickSettingsSheet(
            state: state,
            update: model.updateGlobalStreamSettings,
            reset: model.resetGlobalStreamSettings,
            dismiss: { navigation.send(.closeSheet) }
        )
    }

    @ViewBuilder private var sessionControlsSheet: some View {
        let session = model.sessionFacts
        if let state = sessionBarState(sessions: session.sessions, lowPower: session.lowPower) {
            SessionControlsSheet(
                state: state,
                dim: {
                    navigation.send(.closeSheet)
                    navigation.send(.dim)
                },
                reconnect: model.reconnectAllFailed,
                reconnectSession: model.reconnectSession,
                openMouse: { connectionId in
                    navigation.send(.closeSheet)
                    model.openMouse(for: connectionId)
                    navigation.send(.openPlay(.mouse))
                }
            )
            .presentationDetents([.medium])
        } else {
            EmptyView()
        }
    }

    private var padArrangeSheet: some View {
        let orientation: PadArrangeOrientation = window.isCompactHeight ? .landscape : .upright
        let arrangeState = onScreenPadArrangeState(preferences: model.onScreenPadPreferences, orientation: orientation)
        return PadArrangeView(
            state: arrangeState,
            selectSkin: model.setPadSkin,
            updateCluster: { cluster, layout in
                model.updatePadCluster(
                    skin: arrangeState.skin,
                    orientation: arrangeState.orientation,
                    cluster: cluster,
                    offsetX: layout.offsetX,
                    offsetY: layout.offsetY,
                    scale: layout.scale,
                    visible: layout.visible
                )
            },
            reset: { model.resetPadArrange(skin: arrangeState.skin, orientation: arrangeState.orientation) },
            done: { navigation.send(.closeSheet) }
        )
    }
}

extension Sheet: Identifiable {
    var id: Sheet {
        self
    }
}
