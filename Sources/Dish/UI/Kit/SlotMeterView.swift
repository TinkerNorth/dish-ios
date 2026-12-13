// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Adaptive slot occupancy meter (D-75): discrete pips with a 2 pt gap when
/// `maxSlots <= 4`, switching to a proportional fill bar for `5..16` slots.
/// Your controllers fill in `primary`, slots used elsewhere fill in `mutedStrong`
/// without ever naming other devices.
struct SlotMeterState: Equatable {
    let usedByYou: Int
    let usedElsewhere: Int
    let maxSlots: Int
    let summary: String
    let accessibilityLabel: String

    var clampedMax: Int {
        max(maxSlots, 1)
    }

    var clampedYours: Int {
        min(max(usedByYou, 0), clampedMax)
    }

    var clampedElsewhere: Int {
        min(max(usedElsewhere, 0), max(clampedMax - clampedYours, 0))
    }

    var usesPips: Bool {
        clampedMax <= 4
    }
}

struct SlotMeterView: View {
    let state: SlotMeterState

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            if state.usesPips {
                pips
            } else {
                proportionalBar
            }
            Text(state.summary)
                .font(DishFont.monoDetail)
                .monospacedDigit()
                .foregroundStyle(DishTheme.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.accessibilityLabel)
    }

    private var pips: some View {
        HStack(spacing: DishSpace.s1) {
            ForEach(0 ..< state.clampedMax, id: \.self) { index in
                RoundedRectangle(cornerRadius: DishSize.slotMeterCorner, style: .continuous)
                    .fill(pipColor(for: index))
                    .frame(height: DishSize.slotMeterHeight)
            }
        }
    }

    private var proportionalBar: some View {
        GeometryReader { proxy in
            let totalWidth = proxy.size.width
            let total = CGFloat(state.clampedMax)
            let yoursWidth = totalWidth * CGFloat(state.clampedYours) / total
            let elsewhereWidth = totalWidth * CGFloat(state.clampedElsewhere) / total
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: DishSize.slotMeterCorner, style: .continuous)
                    .fill(DishTheme.surfaceDim)
                HStack(spacing: 0) {
                    if yoursWidth > 0 {
                        Rectangle()
                            .fill(DishTheme.primary)
                            .frame(width: yoursWidth)
                    }
                    if elsewhereWidth > 0 {
                        Rectangle()
                            .fill(DishTheme.mutedStrong)
                            .frame(width: elsewhereWidth)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DishSize.slotMeterCorner, style: .continuous))
            }
        }
        .frame(height: DishSize.slotMeterHeight)
    }

    private func pipColor(for index: Int) -> Color {
        if index < state.clampedYours {
            return DishTheme.primary
        }
        if index < state.clampedYours + state.clampedElsewhere {
            return DishTheme.mutedStrong
        }
        return DishTheme.surfaceDim
    }
}
