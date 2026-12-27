// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

extension View {
    /// Give discovery its own row outside the scroll view. A safe-area inset
    /// lets card buttons scroll behind the status and receive taps through it.
    func discoveryProgress(
        _ label: String?,
        compactLabel: String = L10n.app.searching,
        inset: CGFloat = DishSpace.page
    ) -> some View {
        VStack(spacing: 0) {
            if let label {
                HStack(spacing: DishSpace.s3) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                    ViewThatFits(in: .horizontal) {
                        Text(label).fixedSize()
                        Text(compactLabel)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(label)
                    }
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                }
                .padding(.horizontal, inset)
                .padding(.vertical, DishSpace.s2)
                .frame(maxWidth: DishSize.contentMaxReading, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(DishTheme.background)
            }
            self
        }
    }
}
