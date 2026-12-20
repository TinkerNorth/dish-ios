// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Leaf 1 Hz RTT readout for a single online PC. Observes strictly that host's
/// `ConnectionTelemetry` via `model.liveLatencyMs(for:)` so cards, lists, grids,
/// detail pages, and tabs never invalidate on heartbeat ticks.
struct PcLiveOnlineStatusLabel: View {
    let connectionId: String
    let font: Font
    let color: Color

    @Environment(AppModel.self) private var model

    var body: some View {
        Text(pcOnlineStatusText(latencyMs: model.liveLatencyMs(for: connectionId)))
            .font(font)
            .foregroundStyle(color)
    }
}
