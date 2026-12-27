// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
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
        Group {
            if reading.items.isEmpty {
                Text(reading.text)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DishSpace.s5) {
                        ForEach(reading.items) { item in
                            measurement(item)
                        }
                    }
                    .fixedSize()
                    VStack(alignment: .leading, spacing: DishSpace.s2) {
                        ForEach(reading.items) { item in
                            measurement(item)
                        }
                    }
                }
            }
        }
        .font(DishFont.monoDetail)
        .monospacedDigit()
        .foregroundStyle(DishTheme.onSurface)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(reading.spoken))
    }

    private func measurement(_ item: BindingRateItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DishSpace.s2) {
            if let symbol = item.symbol {
                Image(systemName: symbol)
            }
            Text(item.value)
        }
    }
}
