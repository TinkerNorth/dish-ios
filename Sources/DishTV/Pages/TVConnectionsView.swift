// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Third canonical place (`Connections`, `D-97`, `D-98`):
/// - Unified paired and LAN-discovered PCs across Satellite, Sunshine, Apollo,
///   Vibepollo, Wolf, and Punktfunk (deduplicated by LAN IP/MAC).
/// - Single-field `Add PC` (`< 800 ms` parallel auto-probe) + `Scan again`.
/// - Inline Local Network primer when not yet primed / denied notice.
package struct TVConnectionsView: View {
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(TVShellState.self) private var shell

    private let words = L10n.app

    package var body: some View {
        let state = tvConnectionsPageState(
            facts: connectionsStore.connectionsFacts,
            deduplicated: connectionsStore.deduplicatedDiscoveredHosts(),
            words: words
        )

        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s12) {
                headerActions(state)
                if state.networkCard == .primer {
                    localNetworkPrimer
                } else if state.networkCard == .denied {
                    localNetworkDeniedCard
                }
                if state.showsPaired {
                    pairedSection(state.paired)
                }
                foundSection(state)
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .onAppear(perform: handleAppear)
        .onDisappear(perform: handleDisappear)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.connections")
    }

    private func headerActions(_ state: TVConnectionsPageState) -> some View {
        HStack(spacing: DishSpace.s5) {
            Button { shell.openAddPc() } label: {
                Label(words.tvAddPc, systemImage: DishSymbol.add)
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .filled))
            .accessibilityIdentifier("tv.connections.addPc")

            Button { connectionsStore.startScan() } label: {
                Label(state.scanTitle, systemImage: DishSymbol.rescan)
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .tonal))
            .disabled(state.scanning)
            .accessibilityIdentifier("tv.connections.scanAgain")

            Spacer(minLength: 0)
        }
        .focusSection()
    }

    private var localNetworkPrimer: some View {
        TVEmptyStateCard(
            symbol: DishSymbol.wifi,
            title: words.localNetwork,
            bodyText: words.homePrimerBody,
            actionTitle: words.scanAgain,
            actionIdentifier: "tv.connections.primeLocalNetwork",
            action: {
                connectionsStore.primeLocalNetwork()
                connectionsStore.startScan()
            }
        )
        .focusSection()
    }

    private var localNetworkDeniedCard: some View {
        TVEmptyStateCard(
            symbol: DishSymbol.warning,
            title: words.cantSeeYourNetwork,
            bodyText: words.cantSeeYourNetworkBody
        )
    }

    private func pairedSection(_ paired: [TVConnectionsPageState.PairedRow]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.paired)
            ForEach(paired) { row in
                pairedRow(row)
            }
        }
        .focusSection()
    }

    private func pairedRow(_ row: TVConnectionsPageState.PairedRow) -> some View {
        HStack(spacing: DishSpace.s5) {
            Button { shell.connectionsPath.append(.pcDetail(id: row.id)) } label: {
                HStack(spacing: DishSpace.s5) {
                    StatusDot(color: row.statusColor)
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(row.name)
                            .font(DishFont.headline)
                            .foregroundStyle(DishTheme.onSurface)
                        Text(row.summary)
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.muted)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: DishSymbol.disclosure)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
            .buttonStyle(TVRowButtonStyle())
            .accessibilityIdentifier("tv.connections.paired.\(row.id)")
        }
    }

    private func foundSection(_ state: TVConnectionsPageState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.foundOnNetwork, detail: state.foundDetail)
            if let noFoundText = state.noFoundText {
                Text(noFoundText)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
                    .accessibilityIdentifier("tv.connections.noFound")
            } else {
                ForEach(state.found) { row in
                    foundRow(row)
                }
            }
        }
        .focusSection()
    }

    private func foundRow(_ row: TVConnectionsPageState.FoundRow) -> some View {
        HStack(spacing: DishSpace.s5) {
            Button { startPairing(row.id) } label: {
                HStack(spacing: DishSpace.s5) {
                    Image(systemName: DishSymbol.pc)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.primary)
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(row.name)
                            .font(DishFont.headline)
                            .foregroundStyle(DishTheme.onSurface)
                        Text(row.detail)
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.muted)
                    }
                    Spacer(minLength: 0)
                    Text(row.actionTitle)
                        .font(DishFont.subheadline.weight(.semibold))
                        .foregroundStyle(DishTheme.primary)
                }
            }
            .buttonStyle(TVRowButtonStyle())
            .accessibilityIdentifier("tv.connections.found.\(row.id)")
        }
    }

    private func startPairing(_ pcId: String) {
        connectionsStore.beginPairing(serverId: pcId)
        shell.openPair(serverId: pcId)
    }

    private func handleAppear() {
        _ = connectionsStore.pageAppeared(.connections)
    }

    private func handleDisappear() {
        connectionsStore.pageDisappeared(.connections)
    }
}
