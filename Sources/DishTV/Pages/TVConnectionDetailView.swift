// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Detailed view for one paired or discovered PC on Apple TV (`D-95`, `D-97`, `D-98`, `D-101`):
/// - Connection actions (`Connect`, `Disconnect`, `Wake PC`, `Put PC to sleep`, `Forget This PC`)
/// - Read-only `Host pipeline` row
/// - Per-PC Stream defaults (`StreamQuickSettings`)
/// - Collapsed `Advanced` section with `Protocol` override (`Auto` / `Satellite` / `Moonlight`)
/// - Playable Apps shortcuts.
package struct TVConnectionDetailView: View {
    let pcId: String

    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(PlaySessionStore.self) private var playStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(TVShellState.self) private var shell
    @Environment(\.dismiss) private var dismiss

    @State private var showAdvanced = false
    @State private var confirmForget = false

    private let words = L10n.app

    package var body: some View {
        let state = tvConnectionDetailPageState(
            pcId: pcId,
            paired: connectionsStore.pairedConnectionsWithoutLatency,
            found: connectionsStore.connectionsFacts.found,
            homeCards: playStore.homePlayCardsFacts,
            power: connectionsStore.pcPowerFacts(for: pcId),
            words: words
        )
        let stream = settingsStore.pcStreamSettingsFacts(for: pcId)

        ScrollView {
            if state.pc != nil {
                VStack(alignment: .leading, spacing: DishSpace.s12) {
                    statusAndActions(state)
                    hostPipelineSection(summary: state.hostPipeline)
                    appsSection(shortcuts: state.appShortcuts)
                    streamDefaultsSection(isMoonlight: state.isMoonlight, stream: stream)
                    advancedSection(quick: stream.current)
                    forgetSection(needsPairing: state.needsPairing)
                }
                .tvOverscanSafeArea()
            } else {
                TVEmptyStateCard(
                    symbol: DishSymbol.pc,
                    title: words.pc,
                    bodyText: words.pcNoLongerRemembered
                )
                .tvOverscanSafeArea()
            }
        }
        .background(DishTheme.background.ignoresSafeArea())
        .navigationTitle(state.title)
        .confirmationDialog(words.forgetThisPC, isPresented: $confirmForget, titleVisibility: .visible) {
            Button(words.forget, role: .destructive) {
                connectionsStore.forget(pcId)
                dismiss()
            }
            Button(words.cancel, role: .cancel) {}
        } message: {
            Text(paragraph(words.pairingKeyIsDeleted, words.youNeedThePinAgain))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.connectionDetail")
    }

    private func statusAndActions(_ state: TVConnectionDetailPageState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s6) {
            HStack(spacing: DishSpace.s4) {
                StatusDot(color: state.statusColor)
                Text(state.statusText)
                    .font(DishFont.headline)
                    .foregroundStyle(state.statusColor)
                Text(state.statusDetail)
                    .font(DishFont.monoDetail)
                    .foregroundStyle(DishTheme.muted)
            }
            connectionActionButtons(state)
        }
    }

    private func connectionActionButtons(_ state: TVConnectionDetailPageState) -> some View {
        HStack(spacing: DishSpace.s5) {
            if state.online {
                Button { requestPlay(appId: nil) } label: {
                    Label(state.showHereTitle, systemImage: DishSymbol.picture)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .filled))
                .accessibilityIdentifier("tv.pcDetail.showHere")

                Button(words.disconnect) { connectionsStore.disconnect(pcId) }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle))
                    .accessibilityIdentifier("tv.pcDetail.disconnect")

                if state.canSleep {
                    Button { connectionsStore.sleepPc(pcId) } label: {
                        Label(words.sleepPcAction, systemImage: DishSymbol.sleep)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle))
                    .accessibilityIdentifier("tv.pcDetail.sleep")
                }
            } else {
                if let cancelTitle = state.wakeCancelTitle {
                    Button { connectionsStore.cancelWake(pcId) } label: {
                        Label(cancelTitle, systemImage: DishSymbol.close)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal))
                    .accessibilityIdentifier("tv.pcDetail.cancelWake")
                }
                if let wakeTitle = state.wakeActionTitle {
                    Button { connectionsStore.wakePc(pcId) } label: {
                        Label(wakeTitle, systemImage: DishSymbol.wake)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: .filled))
                    .accessibilityIdentifier("tv.pcDetail.wake")
                }
                Button(words.connect) { connectionsStore.connect(pcId) }
                    .buttonStyle(TVActionButtonStyle(emphasis: state.hasLearnedMac ? .tonal : .filled))
                    .accessibilityIdentifier("tv.pcDetail.connect")
            }
            if let stopTitle = state.stopButtonTitle {
                Button(stopTitle) { playStore.performScreen(.stopStreaming, on: pcId) }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle))
            }
        }
        .focusSection()
    }

    private func hostPipelineSection(summary: String) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            TVSectionHeader(title: words.hostPipeline)
            Text(summary)
                .font(DishFont.mono)
                .foregroundStyle(DishTheme.onSurface)
                .padding(DishSpace.s6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                        .fill(DishTheme.surface)
                )
                .accessibilityIdentifier("tv.pcDetail.hostPipeline")
        }
    }

    private func appsSection(shortcuts: [TVPlayTileItem]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.appsSection)
            HStack(spacing: DishSpace.s5) {
                Button {
                    if shell.selectedTab == .home {
                        shell.homePath.append(.allApps(pcId: pcId))
                    } else {
                        shell.connectionsPath.append(.allApps(pcId: pcId))
                    }
                } label: {
                    Label(words.libraryTitle, systemImage: DishSymbol.library)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                .accessibilityIdentifier("tv.pcDetail.library")

                ForEach(shortcuts) { tile in
                    Button(tile.title) {
                        requestPlay(appId: tile.appId)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: tile.isSelected ? .tonal : .subtle, compact: true))
                    .disabled(!tile.isEnabled)
                }
            }
            .focusSection()
        }
    }

    private func streamDefaultsSection(isMoonlight: Bool, stream: PcStreamSettingsFacts) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.tvStreamDefaults)
            TVStreamSettingsGrid(
                current: stream.current,
                display: stream.display,
                capabilities: stream.capabilityGate,
                sparseOverrides: stream.sparse,
                inherited: stream.inherited,
                isMoonlight: isMoonlight,
                onUpdate: { mutate in settingsStore.updateQuickSettings(for: pcId, mutate) },
                onReset: { settingsStore.resetQuickSettings(for: pcId) }
            )
        }
    }

    private func requestPlay(appId: String?) {
        if case let .openJoinChoice(joinPcId, joinAppId) = playStore.requestPlay(appId: appId, on: pcId) {
            shell.openMultiStreamJoin(pcId: joinPcId, appId: joinAppId)
        }
    }

    private func advancedSection(quick: StreamQuickSettings) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            Button { showAdvanced.toggle() } label: {
                HStack(spacing: DishSpace.s3) {
                    Text(words.advanced)
                    Image(systemName: DishSymbol.disclosure)
                }
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            .accessibilityIdentifier("tv.pcDetail.advancedToggle")

            if showAdvanced {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    Text(words.tvProtocolOverride)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                    HStack(spacing: DishSpace.s4) {
                        protocolOverrideButton(title: words.moonlightAuto, value: nil, current: quick.preferredProtocol)
                        protocolOverrideButton(title: words.setupSatellite, value: .satellite, current: quick.preferredProtocol)
                        protocolOverrideButton(title: words.moonlight, value: .moonlight, current: quick.preferredProtocol)
                    }
                    .focusSection()
                }
            }
        }
    }

    private func protocolOverrideButton(
        title: String,
        value: HostProtocolKind?,
        current: HostProtocolKind?
    ) -> some View {
        Button(title) {
            settingsStore.updateQuickSettings(for: pcId) { $0.preferredProtocol = value }
        }
        .buttonStyle(TVActionButtonStyle(emphasis: current == value ? .tonal : .subtle, compact: true))
    }

    private func forgetSection(needsPairing: Bool) -> some View {
        HStack(spacing: DishSpace.s5) {
            if needsPairing {
                Button(words.pair) {
                    connectionsStore.beginPairing(serverId: pcId)
                    shell.openPair(serverId: pcId)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .filled))
            }
            Button(words.forgetThisPC) { confirmForget = true }
                .buttonStyle(TVActionButtonStyle(emphasis: .destructive))
                .accessibilityIdentifier("tv.pcDetail.forget")
        }
        .focusSection()
    }
}
