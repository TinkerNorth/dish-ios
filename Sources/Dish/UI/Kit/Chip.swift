// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// What a chip calls out: the recommended choice, a fast one, or a caveat
/// (ADAPTER on a Lightning iPhone's wired row).
enum ChipTone: Equatable {
    case success
    case primary
    case warning
    case neutral

    var foreground: Color {
        switch self {
        case .success: DishTheme.success
        case .primary: DishTheme.primary
        case .warning: DishTheme.warning
        case .neutral: DishTheme.muted
        }
    }

    var fill: Color {
        switch self {
        case .success: DishTheme.successFill
        case .primary: DishTheme.primaryFill
        case .warning: DishTheme.warningFill
        case .neutral: DishTheme.surfaceDim
        }
    }
}

/// A small tracked badge beside a row's title or a section's eyebrow:
/// BEST, FASTEST, FAST.
struct Chip: View {
    let text: String
    let tone: ChipTone

    var body: some View {
        Text(text)
            .textCase(.uppercase)
            .font(DishFont.eyebrow)
            .tracking(DishSize.eyebrowTracking)
            .foregroundStyle(tone.foreground)
            .padding(.horizontal, DishSpace.s3)
            .padding(.vertical, DishSpace.s1)
            .background(tone.fill, in: RoundedRectangle(cornerRadius: DishSize.chipCorner, style: .continuous))
    }
}

#Preview {
    HStack {
        Chip(text: L10n.app.setupBest, tone: .success)
        Chip(text: L10n.app.setupFast, tone: .primary)
        Chip(text: L10n.app.adapter, tone: .warning)
    }
}
