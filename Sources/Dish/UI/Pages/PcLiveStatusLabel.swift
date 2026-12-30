// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Leaf 1 Hz RTT readout for a single online PC. Observes strictly that host's
/// `ConnectionTelemetry` via `model.liveLatencyMs(for:)` so cards, lists, grids,
/// detail pages, and tabs never invalidate on heartbeat ticks.
struct PcLiveOnlineStatusLabel: View {
    let connectionId: String
    let font: Font
    let color: Color

    @Environment(ConnectionsStore.self) private var connectionsStore

    var body: some View {
        Text(pcOnlineStatusText(latencyMs: connectionsStore.liveLatencyMs(for: connectionId)))
            .font(font)
            .foregroundStyle(color)
    }
}

/// Isolated 1 Hz telemetry leaf observer for `PcDetailPage` (RTT, protocol version,
/// backend, and packet counters) so heartbeat and diagnostics ticks never re-render
/// the surrounding detail page.
struct PcLiveTelemetryObserver: View {
    let connectionId: String
    let backendName: String?

    @Environment(DiagnosticsStore.self) private var diagnosticsStore

    var body: some View {
        if let telemetry = pcLiveTelemetryState(
            host: diagnosticsStore.liveHostDiagnostics(for: connectionId),
            backendName: backendName
        ) {
            Section {
                ForEach(telemetry.rows) { row in
                    LabeledContent(row.label) {
                        Text(row.value)
                            .font(DishFont.monoDetail)
                            .monospacedDigit()
                    }
                    .foregroundStyle(DishTheme.onSurface)
                }
            } header: {
                SectionEyebrow(title: telemetry.title, color: DishTheme.muted)
            }
            .listRowBackground(DishTheme.surface)
        }
    }
}
