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
    @Environment(DiagnosticsStore.self) private var diagnosticsStore
    @Environment(TVShellState.self) private var shell

    private let words = L10n.app

    package var body: some View {
        let facts = connectionsStore.connectionsFacts
        let deduplicatedFound = tvDeduplicatedFoundConnections(
            found: facts.found,
            deduplicated: connectionsStore.deduplicatedDiscoveredHosts()
        )

        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s12) {
                headerActions(scanning: facts.scanning)
                if !facts.localNetworkPrimed {
                    localNetworkPrimer
                } else if facts.localNetwork == .denied {
                    localNetworkDeniedCard
                }
                if !facts.paired.isEmpty {
                    pairedSection(facts.paired)
                }
                foundSection(deduplicatedFound, scanning: facts.scanning)
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .onAppear(perform: handleAppear)
        .onDisappear(perform: handleDisappear)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.connections")
    }

    private func headerActions(scanning: Bool) -> some View {
        HStack(spacing: DishSpace.s5) {
            Button { shell.openAddPc() } label: {
                Label(words.tvAddPc, systemImage: DishSymbol.add)
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .filled))
            .accessibilityIdentifier("tv.connections.addPc")

            Button { connectionsStore.startScan() } label: {
                Label(scanning ? words.searching : words.scanAgain, systemImage: DishSymbol.rescan)
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .tonal))
            .disabled(scanning)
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

    private func pairedSection(_ paired: [ConnectionFact]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.paired)
            ForEach(paired) { pc in
                pairedRow(pc)
            }
        }
        .focusSection()
    }

    private func pairedRow(_ pc: ConnectionFact) -> some View {
        let status = tvConnectionStatus(pc, words: words)
        let pcName = tvConnectionRowName(pc)
        return HStack(spacing: DishSpace.s5) {
            Button { shell.connectionsPath.append(.pcDetail(id: pc.id)) } label: {
                HStack(spacing: DishSpace.s5) {
                    StatusDot(color: status.color)
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(pcName)
                            .font(DishFont.headline)
                            .foregroundStyle(DishTheme.onSurface)
                        Text([status.text, tvConnectionDetail(pc, words: words)].joined(separator: lineSeparator))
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
            .accessibilityIdentifier("tv.connections.paired.\(pc.id)")
        }
    }

    private func foundSection(_ found: [ConnectionFact], scanning: Bool) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.foundOnNetwork, detail: scanning ? words.searching : nil)
            if found.isEmpty {
                Text(scanning ? words.lookingForPCsOnYourNetwork : words.noNewPCsFound)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
                    .accessibilityIdentifier("tv.connections.noFound")
            } else {
                ForEach(found) { pc in
                    foundRow(pc)
                }
            }
        }
        .focusSection()
    }

    private func foundRow(_ pc: ConnectionFact) -> some View {
        let pcName = tvConnectionRowName(pc)
        return HStack(spacing: DishSpace.s5) {
            Button { startPairing(pc.id) } label: {
                HStack(spacing: DishSpace.s5) {
                    Image(systemName: DishSymbol.pc)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.primary)
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(pcName)
                            .font(DishFont.headline)
                            .foregroundStyle(DishTheme.onSurface)
                        Text(tvConnectionDetail(pc, words: words))
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.muted)
                    }
                    Spacer(minLength: 0)
                    Text(pc.activePairingPin != nil ? words.showCode : words.pair)
                        .font(DishFont.subheadline.weight(.semibold))
                        .foregroundStyle(DishTheme.primary)
                }
            }
            .buttonStyle(TVRowButtonStyle())
            .accessibilityIdentifier("tv.connections.found.\(pc.id)")
        }
    }

    private func startPairing(_ pcId: String) {
        connectionsStore.beginPairing(serverId: pcId)
        shell.openPair(serverId: pcId)
    }

    private func handleAppear() {
        _ = diagnosticsStore.pageAppeared(.connections)
    }

    private func handleDisappear() {
        diagnosticsStore.pageDisappeared(.connections)
    }
}
