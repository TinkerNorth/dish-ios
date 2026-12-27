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
    @Environment(AppModel.self) private var model
    @Environment(TVShellState.self) private var shell

    private let words = L10n.app

    package var body: some View {
        let controllers = model.controllersFacts.controllers.filter { $0.id != onScreenSlotId }
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                TVSectionHeader(title: words.controllers)
                if controllers.isEmpty {
                    TVEmptyStateCard(
                        symbol: DishSymbol.controls,
                        title: words.tvNoControllersPaired,
                        bodyText: words.tvPairControllerInstructions
                    )
                    .focusSection()
                    .accessibilityIdentifier("tv.controllers.empty")
                } else {
                    VStack(alignment: .leading, spacing: DishSpace.s5) {
                        ForEach(controllers) { controller in
                            controllerRow(controller)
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

    private func controllerRow(_ controller: ControllerFact) -> some View {
        Button { shell.controllersPath.append(.controllerDetail(id: controller.id)) } label: {
            HStack(spacing: DishSpace.s6) {
                Image(systemName: DishSymbol.controls)
                    .font(DishFont.title)
                    .foregroundStyle(controller.connected ? DishTheme.primary : DishTheme.muted)
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    Text(controller.name)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.onSurface)
                    Text(controllerSummary(controller))
                        .font(DishFont.detail)
                        .foregroundStyle(controller.connected ? DishTheme.muted : DishTheme.disabled)
                }
                Spacer(minLength: 0)
                if let battery = controller.batteryPercent {
                    Text(words.batteryPercent(battery))
                        .font(DishFont.monoDetail)
                        .foregroundStyle(DishTheme.muted)
                }
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityIdentifier("tv.controllers.row.\(controller.id)")
    }

    private func controllerSummary(_ controller: ControllerFact) -> String {
        var parts: [String] = []
        if !controller.connected {
            parts.append(words.notConnected)
        } else if !controller.supported {
            parts.append(words.notSupported)
        } else if let dest = controller.destination {
            parts.append(words.streamingTo(dest.name))
        } else {
            parts.append(words.notBound)
        }
        parts.append(emulatedPadLabel(controller.emulateAs))
        return parts.joined(separator: lineSeparator)
    }

    private func emulatedPadLabel(_ pad: EmulatedPad) -> String {
        switch pad {
        case .xboxWireless: words.skinXbox
        case .dualShock4: words.skinPlayStation
        case .dualSense: words.skinDualSense
        case .dualSenseEdge: words.skinDualSense
        case .switchPro: words.skinSwitch
        }
    }
}
