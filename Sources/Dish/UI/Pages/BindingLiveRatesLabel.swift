// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Isolated 1 Hz leaf observer for a live binding card's `Rates` cell
/// (`500 Hz · 250 Hz · 4 ms`) so heartbeat RTT and pad rate ticks never invalidate
/// `HomePage` or the surrounding `BindingCardView` (D-82).
struct BindingLiveRatesLabel: View {
    let slotId: String
    let connectionId: String
    let kind: BindingRateKind

    @Environment(AppModel.self) private var model

    var body: some View {
        let reading = bindingRates(kind, model.livePadRates(for: slotId), latencyMs: model.liveLatencyMs(for: connectionId))
        Text(reading.text)
            .font(DishFont.monoDetail)
            .monospacedDigit()
            .foregroundStyle(DishTheme.onSurface)
            .accessibilityLabel(Text(reading.spoken))
    }
}
