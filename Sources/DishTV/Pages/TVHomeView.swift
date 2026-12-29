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
            moonlightAppsByPc: screenPlay.moonlightAppsByPc,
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
        let fetchArt = makeArtworkFetcher()
        return VStack(alignment: .leading, spacing: DishSpace.s5) {
            laneHeader(lane)
            LazyVGrid(columns: tileColumns, spacing: DishSpace.s6) {
                ForEach(lane.tiles) { tile in
                    laneTileCard(tile: tile, lane: lane, fetchArt: fetchArt)
                }
            }
            .focusSection()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.home.lane.\(lane.id)")
    }

    private func laneTileCard(
        tile: TVPlayTileItem,
        lane: TVPlayLaneItem,
        fetchArt: @escaping DishArtworkFetcher
    ) -> some View {
        let detailAction: (@MainActor () -> Void)? = tile.isAllApps
            ? nil
            : { @MainActor in shell.homePath.append(.gameDetail(pcId: lane.id, appId: tile.appId)) }
        let canClose = tile.isRunning && tile.appId != ScreenDecisions.desktopAppId
        let closeAction: (@MainActor () -> Void)? = canClose
            ? { @MainActor in model.closeScreenApp(tile.appId, on: lane.id) }
            : nil
        return TVPlayTileCard(
            tile: tile,
            fetchArt: fetchArt,
            onOpenDetail: detailAction,
            onCloseApp: closeAction,
            action: { handleTilePress(tile, lane: lane) }
        )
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
        case let .joinStream(pcId):
            laneIconButton(words.joinStreamAction, symbol: DishSymbol.viewers, emphasis: .filled, id: "tv.home.join.\(pcId)") {
                shell.openMultiStreamJoin(pcId: pcId, appId: nil)
            }
        case let .returnToStream(pcId):
            laneIconButton(words.returnToStreamAction, symbol: DishSymbol.resume, emphasis: .filled, id: "tv.home.return.\(pcId)") {
                requestPlay(appId: nil, on: pcId)
            }
        case let .leaveStream(pcId):
            laneIconButton(words.leaveStreamAction, symbol: DishSymbol.leaveStream, emphasis: .subtle, id: "tv.home.leave.\(pcId)") {
                model.stopScreenStreaming(on: pcId)
            }
        case let .stopCasting(pcId):
            laneIconButton(words.stopCastingAction, symbol: DishSymbol.stop, emphasis: .subtle, id: "tv.home.stop.\(pcId)") {
                model.stopScreenStreaming(on: pcId)
            }
        case let .stop(pcId):
            laneIconButton(words.stopAction, symbol: DishSymbol.stop, emphasis: .subtle, id: "tv.home.stop.\(pcId)") {
                model.stopScreenStreaming(on: pcId)
            }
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

    private func laneIconButton(
        _ title: String,
        symbol: String,
        emphasis: TVActionButtonStyle.Emphasis,
        id: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(TVActionButtonStyle(emphasis: emphasis, compact: true))
        .accessibilityIdentifier(id)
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
            requestPlay(appId: tile.appId, on: lane.id)
        }
    }

    private func requestPlay(appId: String?, on pcId: String) {
        if case let .openJoinChoice(joinPcId, joinAppId) = model.requestPlay(appId: appId, on: pcId) {
            shell.openMultiStreamJoin(pcId: joinPcId, appId: joinAppId)
        }
    }

    private func beginPair(_ pcId: String) {
        model.beginPairing(serverId: pcId)
        shell.openPair(serverId: pcId)
    }

    private func makeArtworkFetcher() -> DishArtworkFetcher {
        let appModel = model
        return { request, etag in
            await appModel.fetchAppArtworkBytes(
                pcId: request.pcId,
                appId: request.appId,
                kind: request.kind,
                ifNoneMatch: etag
            )
        }
    }
}

/// Widescreen 16:9 (or 2:3 poster) 10-foot Play card tile (`D-97`, `D-104`) with
/// cached artwork behind `DishTheme.artScrim` / `DishTheme.artOnScrim` and
/// hold-Select `.contextMenu` (`Play`, `Details and settings`, `Close app`).
package struct TVPlayTileCard: View {
    let tile: TVPlayTileItem
    var aspectRatio: CGFloat = 16.0 / 9.0
    var fetchArt: DishArtworkFetcher = noOpArtworkFetcher
    var onPlay: (@MainActor () -> Void)?
    var playMenuTitle: String?
    var onOpenDetail: (@MainActor () -> Void)?
    var onCloseApp: (@MainActor () -> Void)?
    let action: @MainActor () -> Void

    private let words = L10n.app

    package var body: some View {
        let hasArt = tile.artworkRequest != nil
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                if let artRequest = tile.artworkRequest {
                    DishArtworkView(request: artRequest, contentMode: .fill, fetch: fetchArt) {
                        DishArtworkFallbackTile(
                            appId: tile.appId,
                            title: tile.title,
                            symbol: tile.symbol,
                            isBigPicture: tile.isBigPicture,
                            sourceBadge: tile.sourceBadge
                        )
                    }
                    LinearGradient(
                        colors: [.clear, DishTheme.artScrim],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    HStack {
                        if !hasArt {
                            tileGlyph
                        }
                        Spacer(minLength: 0)
                        if tile.isRunning {
                            StatusDot(color: DishTheme.success)
                        }
                    }
                    Spacer(minLength: 0)
                    Text(tile.title)
                        .font(DishFont.headline)
                        .foregroundStyle(titleColor(hasArt: hasArt))
                        .lineLimit(2)
                    if let subtitle = tile.subtitle {
                        Text(subtitle)
                            .font(DishFont.caption)
                            .foregroundStyle(hasArt ? DishTheme.artOnScrim : DishTheme.primary)
                            .lineLimit(1)
                    }
                }
                .padding(DishSpace.s6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: TVMetrics.tileRadius, style: .continuous))
        }
        .buttonStyle(TVTileButtonStyle(selected: tile.isSelected))
        .contextMenu { tileContextMenu }
        .disabled(!tile.isEnabled)
        .accessibilityLabel(Text(tile.accessibilityLabel))
        .accessibilityIdentifier("tv.playTile.\(tile.pcId).\(tile.appId)")
    }

    @ViewBuilder private var tileContextMenu: some View {
        if !tile.isAllApps {
            Button(playMenuTitle ?? words.playSection, systemImage: DishSymbol.resume, action: onPlay ?? action)
            if let onOpenDetail {
                Button(words.detailsAndSettingsAction, systemImage: DishSymbol.quality, action: onOpenDetail)
            }
            if let onCloseApp {
                Button(words.closeAppAction, systemImage: DishSymbol.closeApp, role: .destructive, action: onCloseApp)
            }
        }
    }

    private func titleColor(hasArt: Bool) -> Color {
        if !tile.isEnabled {
            return DishTheme.disabled
        }
        return hasArt ? DishTheme.artOnScrim : DishTheme.onSurface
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
