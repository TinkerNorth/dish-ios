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
/// - Playable Apps shortcuts
package struct TVConnectionDetailView: View {
    let pcId: String

    @Environment(AppModel.self) private var model
    @Environment(TVShellState.self) private var shell
    @Environment(\.dismiss) private var dismiss

    @State private var showAdvanced = false
    @State private var confirmForget = false

    private let words = L10n.app

    package var body: some View {
        let pc = findConnection()
        let screen = model.screenPlayFacts.pcs.first { $0.id == pcId }
        let quick = model.quickSettings(for: pcId)
        let title = pc?.name.isEmpty == false ? (pc?.name ?? words.pc) : (pc?.address ?? words.pc)

        ScrollView {
            if let pc {
                VStack(alignment: .leading, spacing: DishSpace.s12) {
                    statusAndActions(pc: pc, screen: screen)
                    hostPipelineSection(screen: screen)
                    appsSection(pc: pc, screen: screen)
                    streamDefaultsSection(quick: quick)
                    advancedSection(quick: quick)
                    forgetSection(pc: pc)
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
        .navigationTitle(title)
        .confirmationDialog(words.forgetThisPC, isPresented: $confirmForget, titleVisibility: .visible) {
            Button(words.forget, role: .destructive) {
                model.forget(pcId)
                dismiss()
            }
            Button(words.cancel, role: .cancel) {}
        } message: {
            Text(paragraph(words.pairingKeyIsDeleted, words.youNeedThePinAgain))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.connectionDetail")
    }

    private func findConnection() -> ConnectionFact? {
        model.pairedConnectionsWithoutLatency.first { $0.id == pcId }
            ?? model.connectionsFacts.found.first { $0.id == pcId }
    }

    private func statusAndActions(pc: ConnectionFact, screen: PcScreenFact?) -> some View {
        let status = tvConnectionStatus(pc, words: words)
        return VStack(alignment: .leading, spacing: DishSpace.s6) {
            HStack(spacing: DishSpace.s4) {
                StatusDot(color: status.color)
                Text(status.text)
                    .font(DishFont.headline)
                    .foregroundStyle(status.color)
                Text(tvConnectionDetail(pc, words: words))
                    .font(DishFont.monoDetail)
                    .foregroundStyle(DishTheme.muted)
            }
            connectionActionButtons(pc: pc, screen: screen, online: status.online)
        }
    }

    private func connectionActionButtons(pc: ConnectionFact, screen: PcScreenFact?, online: Bool) -> some View {
        let hasMac = model.pcHasLearnedMac(for: pcId)
        let waking = model.isWakingPc(pcId)
        return HStack(spacing: DishSpace.s5) {
            if online {
                Button { model.showScreenHere(on: pcId) } label: {
                    Label(words.showHere, systemImage: DishSymbol.picture)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .filled))
                .accessibilityIdentifier("tv.pcDetail.showHere")

                Button(words.disconnect) { model.disconnect(pcId) }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle))
                    .accessibilityIdentifier("tv.pcDetail.disconnect")

                if pc.kind == .satellite {
                    Button { model.sleepPc(pcId) } label: {
                        Label(words.sleepPcAction, systemImage: DishSymbol.sleep)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle))
                    .accessibilityIdentifier("tv.pcDetail.sleep")
                }
            } else {
                if hasMac {
                    Button { model.wakePc(pcId) } label: {
                        Label(waking ? words.wakingPcStatus : words.wakePcAction, systemImage: DishSymbol.wake)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: .filled))
                    .disabled(waking)
                    .accessibilityIdentifier("tv.pcDetail.wake")
                }
                Button(words.connect) { model.connect(pcId) }
                    .buttonStyle(TVActionButtonStyle(emphasis: hasMac ? .tonal : .filled))
                    .accessibilityIdentifier("tv.pcDetail.connect")
            }
            if (screen?.state?.video.placement ?? .none) != .none {
                Button(words.stopAction) { model.stopScreenStreaming(on: pcId) }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle))
            }
        }
        .focusSection()
    }

    private func hostPipelineSection(screen: PcScreenFact?) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            TVSectionHeader(title: words.hostPipeline)
            Text(tvHostPipelineSummary(screen: screen, words: words))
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

    private func appsSection(pc: ConnectionFact, screen: PcScreenFact?) -> some View {
        let apps = tvAllApps(pc: pc, screen: screen, words: words)
        return VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.appsSection)
            HStack(spacing: DishSpace.s5) {
                ForEach(apps.prefix(4)) { tile in
                    Button(tile.title) {
                        model.pressPlayAppTile(appId: tile.appId, on: pcId, cardStaysInView: false)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: tile.isSelected ? .tonal : .subtle, compact: true))
                    .disabled(!tile.isEnabled)
                }
            }
            .focusSection()
        }
    }

    private func streamDefaultsSection(quick: StreamQuickSettings) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.tvStreamDefaults)
            HStack(spacing: DishSpace.s5) {
                Button {
                    let all = StreamResolutionPreset.allCases
                    let idx = all.firstIndex(of: quick.resolution) ?? 0
                    let next = all[(idx + 1) % all.count]
                    model.updateQuickSettings(for: pcId) { $0.resolution = next }
                } label: {
                    Text([words.resolutionLabel, quick.resolution.rawValue].joined(separator: lineSeparator))
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))

                Button {
                    let all = StreamCodecPreset.allCases
                    let idx = all.firstIndex(of: quick.codec) ?? 0
                    let next = all[(idx + 1) % all.count]
                    model.updateQuickSettings(for: pcId) { $0.codec = next }
                } label: {
                    Text([words.codecLabel, quick.codec.rawValue].joined(separator: lineSeparator))
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))

                Button {
                    model.updateQuickSettings(for: pcId) { $0.virtualDisplay.toggle() }
                } label: {
                    Text([words.virtualDisplay, quick.virtualDisplay ? words.capabilityActive : words.off].joined(separator: lineSeparator))
                }
                .buttonStyle(TVActionButtonStyle(emphasis: quick.virtualDisplay ? .tonal : .subtle, compact: true))

                if quick != .defaults {
                    Button(words.resetToAuto) { model.resetQuickSettings(for: pcId) }
                        .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                }
            }
            .focusSection()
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
            model.updateQuickSettings(for: pcId) { $0.preferredProtocol = value }
        }
        .buttonStyle(TVActionButtonStyle(emphasis: current == value ? .tonal : .subtle, compact: true))
    }

    private func forgetSection(pc: ConnectionFact) -> some View {
        HStack(spacing: DishSpace.s5) {
            if pc.state == .needsPairing {
                Button(words.pair) {
                    model.beginPairing(serverId: pcId)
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
