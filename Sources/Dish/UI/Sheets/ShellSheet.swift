// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// What a sheet shows: the tabs and the setup cover each present the one
/// the navigation holds, through this switch.
struct ShellSheet: View {
    let sheet: Sheet

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation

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
            dismiss: { navigation.send(.closeSheet) }
        )
    }
}

extension Sheet: Identifiable {
    var id: Sheet {
        self
    }
}
