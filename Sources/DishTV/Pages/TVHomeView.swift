// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// First canonical place (`Home`, `D-97`):
/// - **Play Lanes FIRST** across the `1740 pt` safe width (`90 × 60 pt` overscan),
///   4 widescreen 16:9 app tiles per lane (`Desktop` + top apps; >4 → 3 + `All apps`).
/// - Supports `Wake PC` / Wake-and-Play on sleeping PCs with learned MAC (`D-101`).
/// - Automatically collapses empty controller sections when zero gamepads are paired
///   to Apple TV, showing one calm footer line while keeping phone co-op seamless.
package struct TVHomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(TVShellState.self) private var shell

    private let words = L10n.app
    private let tileColumns = Array(repeating: GridItem(.flexible(), spacing: DishSpace.s6), count: 4)

    package var body: some View {
        let paired = model.pairedConnectionsWithoutLatency
        let screenPlay = model.screenPlayFacts
        let lanes = tvPlayLanes(
            paired: paired,
            screenPcs: screenPlay.pcs,
            wakingPcIds: model.wakingPcIds,
            macResolver: model.pcHasLearnedMac,
            words: words
        )
        let controllers = physicalControllers
        let bound = controllers.filter { $0.destination != nil }
        let available = controllers.filter { $0.destination == nil && $0.connected }

        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s12) {
                if lanes.isEmpty {
                    emptyHomeSection
                } else {
                    playLanesSection(lanes)
                }
                if !bound.isEmpty {
                    activeBindingsSection(bound)
                }
                if !available.isEmpty {
                    availableControllersSection(available)
                }
                if bound.isEmpty, available.isEmpty, !lanes.isEmpty {
                    Text(words.tvConnectControllerOrPhone)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                        .accessibilityIdentifier("tv.home.noControllersFooter")
                }
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .onAppear { _ = model.pageAppeared(.home) }
        .onDisappear { model.pageDisappeared(.home) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.home")
    }

    private var physicalControllers: [ControllerFact] {
        model.controllersFacts.controllers.filter { $0.id != onScreenSlotId }
    }

    private var emptyHomeSection: some View {
        TVEmptyStateCard(
            symbol: DishSymbol.picture,
            title: words.tvNothingToPlayYet,
            bodyText: words.tvPairPcToPlayBody,
            actionTitle: words.addAConnection,
            actionIdentifier: "tv.home.addConnection",
            action: { shell.selectedTab = .connections }
        )
        .focusSection()
    }

    private func playLanesSection(_ lanes: [TVPlayLaneItem]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s12) {
            TVSectionHeader(title: words.playSection)
                .accessibilityIdentifier("home.playSection")
            ForEach(lanes) { lane in
                playLane(lane)
            }
        }
    }

    private func playLane(_ lane: TVPlayLaneItem) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            laneHeader(lane)
            LazyVGrid(columns: tileColumns, spacing: DishSpace.s6) {
                ForEach(lane.tiles) { tile in
                    TVPlayTileCard(tile: tile) {
                        handleTilePress(tile, lane: lane)
                    }
                }
            }
            .focusSection()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.home.lane.\(lane.id)")
    }

    private func laneHeader(_ lane: TVPlayLaneItem) -> some View {
        HStack(spacing: DishSpace.s5) {
            Button { shell.homePath.append(.pcDetail(id: lane.id)) } label: {
                HStack(spacing: DishSpace.s4) {
                    StatusDot(color: lane.statusColor)
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(lane.pcName)
                            .font(DishFont.headline)
                            .foregroundStyle(DishTheme.onSurface)
                        Text([lane.statusText, lane.detail].filter { !$0.isEmpty }.joined(separator: lineSeparator))
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.muted)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            .accessibilityIdentifier("tv.home.laneHeader.\(lane.id)")

            Spacer(minLength: 0)

            if let headerAction = lane.headerAction {
                laneTrailingButton(headerAction)
            }
        }
        .focusSection()
    }

    @ViewBuilder
    private func laneTrailingButton(_ action: TVLaneHeaderAction) -> some View {
        switch action {
        case let .wake(pcId, waking):
            Button { model.wakePc(pcId) } label: {
                Label(waking ? words.wakingPcStatus : words.wakePcAction, systemImage: DishSymbol.wake)
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
            .disabled(waking)
            .accessibilityIdentifier("tv.home.wake.\(pcId)")
        case let .stop(pcId):
            Button { model.stopScreenStreaming(on: pcId) } label: {
                Label(words.stopAction, systemImage: DishSymbol.stop)
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            .accessibilityIdentifier("tv.home.stop.\(pcId)")
        case let .reconnect(pcId):
            Button(words.connect) { model.reconnect(pcId) }
                .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                .accessibilityIdentifier("tv.home.connect.\(pcId)")
        case let .pair(pcId):
            Button(words.pair) { beginPair(pcId) }
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.home.pair.\(pcId)")
        }
    }

    private func activeBindingsSection(_ controllers: [ControllerFact]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.activeBindings)
            ForEach(controllers) { controller in
                Button { shell.homePath.append(.controllerDetail(id: controller.id)) } label: {
                    HStack(spacing: DishSpace.s5) {
                        Image(systemName: DishSymbol.controls)
                            .font(DishFont.headline)
                            .foregroundStyle(DishTheme.primary)
                        VStack(alignment: .leading, spacing: DishSpace.s1) {
                            Text(controller.name)
                                .font(DishFont.headline)
                                .foregroundStyle(DishTheme.onSurface)
                            if let dest = controller.destination {
                                Text(words.streamingTo(dest.name))
                                    .font(DishFont.detail)
                                    .foregroundStyle(DishTheme.success)
                            }
                        }
                        Spacer(minLength: 0)
                        if let battery = controller.batteryPercent {
                            Text(words.batteryPercent(battery))
                                .font(DishFont.monoDetail)
                                .foregroundStyle(DishTheme.muted)
                        }
                    }
                }
                .buttonStyle(TVRowButtonStyle())
            }
        }
        .focusSection()
    }

    private func availableControllersSection(_ controllers: [ControllerFact]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.availableControllers)
            ForEach(controllers) { controller in
                Button { shell.homePath.append(.controllerDetail(id: controller.id)) } label: {
                    HStack(spacing: DishSpace.s5) {
                        Image(systemName: DishSymbol.controls)
                            .font(DishFont.headline)
                            .foregroundStyle(DishTheme.muted)
                        VStack(alignment: .leading, spacing: DishSpace.s1) {
                            Text(controller.name)
                                .font(DishFont.headline)
                                .foregroundStyle(DishTheme.onSurface)
                            Text(words.notBound)
                                .font(DishFont.detail)
                                .foregroundStyle(DishTheme.muted)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(TVRowButtonStyle())
            }
        }
        .focusSection()
    }

    private func handleTilePress(_ tile: TVPlayTileItem, lane: TVPlayLaneItem) {
        if tile.isAllApps {
            shell.homePath.append(.allApps(pcId: lane.id))
            return
        }
        if lane.canWakeOnPlay {
            model.wakeAndPlay(pcId: lane.id, appId: tile.appId)
        } else {
            model.pressPlayAppTile(appId: tile.appId, on: lane.id, cardStaysInView: false)
        }
    }

    private func beginPair(_ pcId: String) {
        model.beginPairing(serverId: pcId)
        shell.openPair(serverId: pcId)
    }
}

/// Widescreen 16:9 10-foot Play card tile (`D-97`).
package struct TVPlayTileCard: View {
    let tile: TVPlayTileItem
    let action: @MainActor () -> Void

    package var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                HStack {
                    tileGlyph
                    Spacer(minLength: 0)
                    if tile.isRunning {
                        StatusDot(color: DishTheme.success)
                    }
                }
                Spacer(minLength: 0)
                Text(tile.title)
                    .font(DishFont.headline)
                    .foregroundStyle(tile.isEnabled ? DishTheme.onSurface : DishTheme.disabled)
                    .lineLimit(2)
                if let subtitle = tile.subtitle {
                    Text(subtitle)
                        .font(DishFont.caption)
                        .foregroundStyle(DishTheme.primary)
                        .lineLimit(1)
                }
            }
            .padding(DishSpace.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
        }
        .buttonStyle(TVTileButtonStyle(selected: tile.isSelected))
        .disabled(!tile.isEnabled)
        .accessibilityLabel(Text(tile.accessibilityLabel))
        .accessibilityIdentifier("tv.playTile.\(tile.pcId).\(tile.appId)")
    }

    @ViewBuilder
    private var tileGlyph: some View {
        if tile.isBigPicture {
            DishImage.appBigPicture
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: TVMetrics.glyphXl, height: TVMetrics.glyphXl)
                .foregroundStyle(tile.isEnabled ? DishTheme.primary : DishTheme.disabled)
        } else {
            Image(systemName: tile.symbol)
                .font(DishFont.title)
                .foregroundStyle(tile.isEnabled ? DishTheme.primary : DishTheme.disabled)
        }
    }
}
