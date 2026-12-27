// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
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

    var yoursFraction: Double {
        Double(clampedYours) / Double(clampedMax)
    }

    var elsewhereFraction: Double {
        Double(clampedElsewhere) / Double(clampedMax)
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
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: DishSize.slotMeterCorner, style: .continuous)
                .fill(DishTheme.surfaceDim)
            SlotBarLayout(yoursFraction: state.yoursFraction, elsewhereFraction: state.elsewhereFraction) {
                Rectangle().fill(DishTheme.primary)
                Rectangle().fill(DishTheme.mutedStrong)
            }
            .clipShape(RoundedRectangle(cornerRadius: DishSize.slotMeterCorner, style: .continuous))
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

private struct SlotBarLayout: Layout {
    let yoursFraction: Double
    let elsewhereFraction: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: DishSize.slotMeterHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let yoursWidth = bounds.width * CGFloat(yoursFraction)
        let elsewhereWidth = bounds.width * CGFloat(elsewhereFraction)
        subviews[0].place(
            at: bounds.origin,
            proposal: ProposedViewSize(width: yoursWidth, height: bounds.height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + yoursWidth, y: bounds.minY),
            proposal: ProposedViewSize(width: elsewhereWidth, height: bounds.height)
        )
    }
}
