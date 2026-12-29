// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Isolated 2 Hz leaf view rendering the opt-in D-96 / D-101 Live Telemetry HUD
/// (`Off | Compact | Full`) at `22 pt` monospaced tabular digits inside Apple TV's
/// `90 × 60 pt` overscan safe area without re-rendering `TVPlayCover`.
package struct TVTelemetryHudView: View {
    let pcId: String
    let mode: TelemetryHudMode
    let audioState: TelemetryAudioState
    let overlayVisible: Bool

    @Environment(AppModel.self) private var model

    package var body: some View {
        let stats = model.livePictureTelemetry(for: pcId)
        let snap = model.screenTelemetrySnapshot(for: pcId)
        let health = model.audioStreamHealth(for: pcId)
        let lines = tvTelemetryLines(
            mode: mode,
            stats: stats,
            snapshot: snap,
            audioHealth: health,
            audioState: audioState
        )
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    Text(line)
                        .font(hudFont)
                        .foregroundStyle(index == 0 ? DishTheme.telemetryHudText : DishTheme.telemetryHudMuted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, DishSpace.s6)
            .padding(.vertical, DishSpace.s4)
            .background(
                RoundedRectangle(cornerRadius: TVMetrics.tileRadius, style: .continuous)
                    .fill(DishTheme.telemetryHudScrim)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TVMetrics.tileRadius, style: .continuous)
                    .strokeBorder(DishTheme.telemetryHudBorder, lineWidth: DishSize.contrastStroke)
            )
            .padding(.top, overlayVisible ? TVMetrics.space24 + DishSpace.s12 : 0)
            .animation(DishMotion.pressOut, value: overlayVisible)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("play.telemetryHud")
        }
    }

    private var hudFont: Font {
        #if os(tvOS)
        TVMetrics.hudMono
        #else
        DishFont.monoDetail.monospacedDigit()
        #endif
    }
}
