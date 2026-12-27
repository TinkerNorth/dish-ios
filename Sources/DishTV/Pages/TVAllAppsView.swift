// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// 10-foot 4-column 16:9 box-art App Library grid pushed from a Play Lane's
/// `All apps` tile (`D-97`).
package struct TVAllAppsView: View {
    let pcId: String

    @Environment(AppModel.self) private var model

    private let words = L10n.app
    private let columns = Array(repeating: GridItem(.flexible(), spacing: DishSpace.s6), count: 4)

    package var body: some View {
        let pc = model.pairedConnectionsWithoutLatency.first { $0.id == pcId }
        let screen = model.screenPlayFacts.pcs.first { $0.id == pcId }
        let apps = tvAllApps(pc: pc, screen: screen, words: words)
        let title = pc?.name.isEmpty == false ? (pc?.name ?? words.allApps) : (screen?.pcName ?? words.allApps)

        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                TVSectionHeader(title: words.allApps, detail: title)
                LazyVGrid(columns: columns, spacing: DishSpace.s6) {
                    ForEach(apps) { tile in
                        VStack(alignment: .leading, spacing: DishSpace.s3) {
                            TVPlayTileCard(tile: tile) {
                                model.pressPlayAppTile(appId: tile.appId, on: pcId, cardStaysInView: false)
                            }
                            if tile.isRunning, tile.appId != ScreenDecisions.desktopAppId {
                                Button(words.closeAppAction) {
                                    model.closeScreenApp(tile.appId, on: pcId)
                                }
                                .buttonStyle(TVActionButtonStyle(emphasis: .destructive, compact: true))
                            }
                        }
                    }
                }
                .focusSection()
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .navigationTitle(title)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.allApps")
    }
}
