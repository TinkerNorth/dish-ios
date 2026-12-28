// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// A tracked, monospaced, upper-cased section eyebrow in the colour its
/// section asks for: the accent to call a section out, muted otherwise.
package struct SectionEyebrow: View {
    package let title: String
    package let color: Color

    package init(title: String, color: Color) {
        self.title = title
        self.color = color
    }

    package var body: some View {
        Text(title)
            .textCase(.uppercase)
            .font(DishFont.eyebrow)
            .tracking(DishSize.eyebrowTracking)
            .foregroundStyle(color)
    }
}

/// The small coloured status dot beside a row's second line.
package struct StatusDot: View {
    package let color: Color

    package init(color: Color) {
        self.color = color
    }

    package var body: some View {
        Circle()
            .fill(color)
            .frame(width: DishSize.statusDot, height: DishSize.statusDot)
    }
}

package extension View {
    /// D-80 Law 5: caps single-column reading and form screens at
    /// `DishSize.contentMaxReading` (`680 pt`), centered on wider viewports.
    func readingColumn() -> some View {
        frame(maxWidth: DishSize.contentMaxReading)
            .frame(maxWidth: .infinity)
            .background(DishTheme.background)
    }
}
