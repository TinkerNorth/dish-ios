// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// 10-foot Apple TV pre-launch Game Detail & sparse Per-Game Stream Settings
/// screen (`TVRoute.gameDetail(pcId, appId)`, `D-103`, `D-104`).
package struct TVGameDetailView: View {
    let pcId: String
    let appId: String

    @Environment(AppModel.self) private var model
    @Environment(TVShellState.self) private var shell
    @State private var confirmCloseApp = false

    private let words = L10n.app
    private let metadataColumns = Array(repeating: GridItem(.flexible(), spacing: DishSpace.s6, alignment: .leading), count: 3)

    package var body: some View {
        let pc = model.pairedConnectionsWithoutLatency.first { $0.id == pcId }
        let screen = model.screenPlayFacts.pcs.first { $0.id == pcId }
        let apps = model.libraryApps(for: pcId)
        let app = apps.first(where: { $0.id == appId })
        let pcName = pc?.name.isEmpty == false ? (pc?.name ?? words.pc) : words.pc
        let title = resolvedTitle(app: app)
        let isDesktop = appId == ScreenDecisions.desktopAppId || app?.kind == "desktop"
        let isRunning = app?.running == true && !isDesktop
        let resolved = model.resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false)
        let sparse = model.perGameSparseSettings(for: pcId, appId: appId)
        let inherited = model.inheritedStreamSettings(for: pcId, appId: appId)
        let playTitle = tvResolvePlayCta(screen: screen, appId: appId, words: words)

        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s12) {
                heroBanner(app: app, title: title, pcName: pcName, isDesktop: isDesktop)
                actionButtons(playTitle: playTitle, isRunning: isRunning)
                metadataSection(app: app)
                VStack(alignment: .leading, spacing: DishSpace.s5) {
                    TVSectionHeader(title: words.gameSettingsTitle, detail: words.appliesOnNextLaunch)
                    TVStreamSettingsGrid(
                        current: resolved,
                        display: model.displayMetrics,
                        capabilities: model.streamCapabilityGate(for: pcId),
                        sparseOverrides: sparse,
                        inherited: inherited,
                        isMoonlight: pc?.kind == .moonlight,
                        onUpdate: updatePerGameSettings,
                        onReset: { model.resetPerGameSettings(for: pcId, appId: appId) }
                    )
                }
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .navigationTitle(title)
        .confirmationDialog(
            words.closeAppConfirmTitle(title),
            isPresented: $confirmCloseApp,
            titleVisibility: .visible
        ) {
            Button(words.closeAppAction, role: .destructive) {
                model.closeScreenApp(appId, on: pcId)
            }
            Button(words.cancel, role: .cancel) {}
        } message: {
            Text(tvCloseAppConfirmMessage(appName: title, screen: screen, words: words))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.gameDetail.\(appId)")
    }

    private func heroArtworkRequest(app: ScreenAppDto?, isDesktop: Bool) -> AppArtworkRequest? {
        guard !isDesktop else { return nil }
        if app?.hasArtwork(for: .hero) == true {
            return AppArtworkRequest(pcId: pcId, appId: appId, kind: .hero, etag: app?.artworkEtag(for: .hero), maxPixelSize: 1280)
        }
        if app?.hasArtwork(for: .cover) == true {
            return AppArtworkRequest(pcId: pcId, appId: appId, kind: .cover, etag: app?.artworkEtag(for: .cover), maxPixelSize: 1280)
        }
        return nil
    }

    private func heroBanner(app: ScreenAppDto?, title: String, pcName: String, isDesktop: Bool) -> some View {
        let request = heroArtworkRequest(app: app, isDesktop: isDesktop)
        return ZStack(alignment: .bottomLeading) {
            DishArtworkView(request: request, contentMode: .fill, fetch: makeArtworkFetcher()) {
                DishArtworkFallbackTile(
                    appId: appId,
                    title: title,
                    symbol: isDesktop ? DishSymbol.pc : DishSymbol.appGeneric,
                    isBigPicture: app?.kind == "steamBigPicture",
                    sourceBadge: GameLibraryFormatting.sourceDisplayName(app?.source, words: words)
                )
            }
            LinearGradient(
                colors: [.clear, DishTheme.artScrim],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(title)
                    .font(DishFont.title)
                    .foregroundStyle(DishTheme.artOnScrim)
                Text(pcName)
                    .font(DishFont.subheadline)
                    .foregroundStyle(DishTheme.artOnScrim)
            }
            .padding(DishSpace.s8)
        }
        .frame(maxWidth: .infinity)
        .frame(height: TVMetrics.drawerWidth)
        .clipShape(RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.contrastStroke)
        )
    }

    private func actionButtons(playTitle: String, isRunning: Bool) -> some View {
        HStack(spacing: DishSpace.s5) {
            Button {
                if case let .openJoinChoice(joinPcId, joinAppId) = model.requestPlay(appId: appId, on: pcId) {
                    shell.openMultiStreamJoin(pcId: joinPcId, appId: joinAppId)
                }
            } label: {
                Label(playTitle, systemImage: DishSymbol.resume)
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .filled))
            .accessibilityIdentifier("tv.gameDetail.play")

            if isRunning {
                Button {
                    confirmCloseApp = true
                } label: {
                    Label(words.closeAppAction, systemImage: DishSymbol.closeApp)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .destructive))
                .accessibilityIdentifier("tv.gameDetail.close")
            }
        }
        .focusSection()
    }

    @ViewBuilder
    private func metadataSection(app: ScreenAppDto?) -> some View {
        let items = metadataItems(app: app)
        if !items.isEmpty {
            LazyVGrid(columns: metadataColumns, spacing: DishSpace.s6) {
                ForEach(items, id: \.0) { label, value in
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(label)
                            .font(DishFont.caption)
                            .foregroundStyle(DishTheme.muted)
                        Text(value)
                            .font(DishFont.subheadline)
                            .foregroundStyle(DishTheme.onSurface)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(DishSpace.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                    .fill(DishTheme.surface)
            )
        }
    }

    private func metadataItems(app: ScreenAppDto?) -> [(String, String)] {
        guard let app else { return [] }
        var out: [(String, String)] = []
        if let lastPlayed = GameLibraryFormatting.formattedLastPlayed(epochSeconds: app.lastPlayed, now: model.clockNow) {
            out.append((words.lastPlayedLabel, lastPlayed))
        }
        if let playtime = GameLibraryFormatting.formattedPlaytime(minutes: app.playtimeMinutes, words: words) {
            out.append((words.playtimeLabel, playtime))
        }
        if let year = app.releaseYear, year > 0 {
            out.append((words.releaseYearLabel, String(year)))
        }
        if !app.genres.isEmpty {
            out.append((words.genresLabel, app.genres.joined(separator: ", ")))
        }
        if let size = GameLibraryFormatting.formattedDiskSize(bytes: app.sizeOnDiskBytes) {
            out.append((words.installSizeLabel, size))
        }
        if let source = GameLibraryFormatting.sourceDisplayName(app.source, words: words) {
            out.append((words.sourceLabel, source))
        }
        return out
    }

    private func resolvedTitle(app: ScreenAppDto?) -> String {
        switch app?.kind {
        case "desktop":
            return words.desktopApp
        case "steamBigPicture":
            return "Steam Big Picture"
        case "playnite":
            return "Playnite"
        default:
            if let name = app?.name, !name.isEmpty {
                return name
            }
            return appId == ScreenDecisions.desktopAppId ? words.desktopApp : appId
        }
    }

    private func updatePerGameSettings(_ mutate: (inout StreamQuickSettings) -> Void) {
        let base = model.inheritedStreamSettings(for: pcId, appId: appId)
        var next = model.resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false)
        mutate(&next)
        let diff = SparseStreamSettings.diff(from: base, to: next)
        model.updatePerGameSparseSettings(for: pcId, appId: appId) { $0 = diff }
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
