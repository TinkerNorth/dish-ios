// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Second canonical place (`Controllers`, `D-97`): lists all TV-attached
/// Bluetooth `GCController`s (DualSense, DualSense Edge, Xbox, Switch Pro,
/// Joy-Con, MFi, opt-in Steam BLE) with Siri Remotes filtered out.
package struct TVControllersView: View {
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(TVShellState.self) private var shell

    private let words = L10n.app

    package var body: some View {
        let rows = tvControllerRows(controllers: controllersStore.controllersFacts.controllers, words: words)
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                TVSectionHeader(title: words.controllers)
                if rows.isEmpty {
                    TVEmptyStateCard(
                        symbol: DishSymbol.controls,
                        title: words.tvNoControllersPaired,
                        bodyText: words.tvPairControllerInstructions
                    )
                    .focusSection()
                    .accessibilityIdentifier("tv.controllers.empty")
                } else {
                    VStack(alignment: .leading, spacing: DishSpace.s5) {
                        ForEach(rows) { row in
                            controllerRow(row)
                        }
                    }
                    .focusSection()
                }
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.controllers")
    }

    private func controllerRow(_ row: TVControllerRowState) -> some View {
        Button { shell.controllersPath.append(.controllerDetail(id: row.id)) } label: {
            HStack(spacing: DishSpace.s6) {
                Image(systemName: DishSymbol.controls)
                    .font(DishFont.title)
                    .foregroundStyle(row.iconColor)
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    Text(row.name)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.onSurface)
                    Text(row.summary)
                        .font(DishFont.detail)
                        .foregroundStyle(row.detailColor)
                }
                Spacer(minLength: 0)
                if let battery = row.batteryText {
                    Text(battery)
                        .font(DishFont.monoDetail)
                        .foregroundStyle(DishTheme.muted)
                }
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityIdentifier("tv.controllers.row.\(row.id)")
    }
}
