// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// Visual emphasis for 10-foot Apple TV action buttons (`D-97`).
package enum TVButtonEmphasis: Equatable, Sendable {
    case filled
    case tonal
    case subtle
    case destructive
}

/// 10-foot focusable Play tile style (`D-97`):
/// - Native `1.07×` parallax lift (`TVMetrics.focusScale`)
/// - Crisp `3 pt` `primary` outer ring (`TVMetrics.focusRing`)
/// - Distinct `4 pt` solid `primary` foot bar + `primaryFill` wash when selected
package struct TVTileButtonStyle: ButtonStyle {
    let selected: Bool
    let cornerRadius: CGFloat

    @Environment(\.isFocused) private var isFocused

    package init(selected: Bool = false, cornerRadius: CGFloat = TVMetrics.tileRadius) {
        self.selected = selected
        self.cornerRadius = cornerRadius
    }

    package func makeBody(configuration: Configuration) -> some View {
        let scale: CGFloat = configuration.isPressed
            ? TVMetrics.pressScale
            : (isFocused ? TVMetrics.focusScale : 1.0)
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(selected ? DishTheme.primaryFill : DishTheme.surface)
            )
            .overlay(alignment: .bottom) {
                if selected {
                    RoundedRectangle(cornerRadius: TVMetrics.barRadius, style: .continuous)
                        .fill(DishTheme.primary)
                        .frame(height: DishSpace.s2)
                        .padding(.horizontal, DishSpace.s6)
                        .padding(.bottom, DishSpace.s2)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isFocused ? DishTheme.primary : DishTheme.cardStroke,
                        lineWidth: isFocused ? TVMetrics.focusRing : DishSize.contrastStroke
                    )
            )
            .shadow(
                color: isFocused ? DishTheme.padGlow : DishTheme.floatingShadow.color,
                radius: isFocused ? DishSpace.s6 : DishSpace.s2,
                x: 0,
                y: isFocused ? DishSpace.s3 : DishSpace.s1
            )
            .scaleEffect(scale)
            .animation(DishMotion.pressIn, value: isFocused)
            .animation(DishMotion.pressIn, value: configuration.isPressed)
    }
}

/// 10-foot pill/capsule action button style honoring `66 pt` minimum focus target,
/// `3 pt` `primary` focus ring, and `1.07×` lift (`D-97`).
package struct TVActionButtonStyle: ButtonStyle {
    let emphasis: TVButtonEmphasis
    let compact: Bool

    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled

    package init(emphasis: TVButtonEmphasis = .tonal, compact: Bool = false) {
        self.emphasis = emphasis
        self.compact = compact
    }

    package func makeBody(configuration: Configuration) -> some View {
        let scale: CGFloat = configuration.isPressed
            ? TVMetrics.pressScale
            : (isFocused ? TVMetrics.focusScale : 1.0)
        configuration.label
            .font(compact ? DishFont.detail.weight(.semibold) : DishFont.subheadline.weight(.semibold))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, compact ? DishSpace.s6 : DishSpace.s8)
            .frame(minHeight: TVMetrics.target)
            .background(
                RoundedRectangle(cornerRadius: TVMetrics.tileRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TVMetrics.tileRadius, style: .continuous)
                    .strokeBorder(
                        isFocused ? DishTheme.primary : borderColor,
                        lineWidth: isFocused ? TVMetrics.focusRing : DishSize.contrastStroke
                    )
            )
            .shadow(
                color: isFocused ? DishTheme.padGlow : .clear,
                radius: isFocused ? DishSpace.s5 : 0,
                x: 0,
                y: isFocused ? DishSpace.s2 : 0
            )
            .scaleEffect(scale)
            .opacity(isEnabled ? 1.0 : DishOpacity.disabled)
            .animation(DishMotion.pressIn, value: isFocused)
            .animation(DishMotion.pressIn, value: configuration.isPressed)
    }

    private var backgroundColor: Color {
        if !isEnabled {
            return DishTheme.disabledFill
        }
        switch emphasis {
        case .filled: return DishTheme.primary
        case .tonal: return DishTheme.primaryFill
        case .subtle: return DishTheme.surfaceDim
        case .destructive: return DishTheme.errorDim
        }
    }

    private var foregroundColor: Color {
        if !isEnabled {
            return DishTheme.disabled
        }
        switch emphasis {
        case .filled: return DishTheme.onPrimary
        case .tonal: return DishTheme.onPrimaryFill
        case .subtle: return DishTheme.onSurface
        case .destructive: return DishTheme.error
        }
    }

    private var borderColor: Color {
        switch emphasis {
        case .filled: DishTheme.primary
        case .tonal: DishTheme.outline
        case .subtle: DishTheme.cardStroke
        case .destructive: DishTheme.error
        }
    }
}

/// 10-foot list/card row style: never scales aggressively so stacked rows and
/// containers never clip (`D-97`), highlighting focus with a crisp `3 pt` ring.
package struct TVRowButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    package init() {}

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, DishSpace.s8)
            .padding(.vertical, DishSpace.s5)
            .frame(maxWidth: .infinity, minHeight: TVMetrics.target, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                    .fill(isFocused ? DishTheme.surfaceFloating : DishTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                    .strokeBorder(
                        isFocused ? DishTheme.primary : DishTheme.cardStroke,
                        lineWidth: isFocused ? TVMetrics.focusRing : DishSize.contrastStroke
                    )
            )
            .scaleEffect(configuration.isPressed ? TVMetrics.pressScale : 1.0)
            .animation(DishMotion.pressIn, value: isFocused)
    }
}

/// Reusable 10-foot section header (`eyebrow` + optional trailing metadata).
package struct TVSectionHeader: View {
    let title: String
    var detail: String?

    package init(title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    package var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DishSpace.s4) {
            SectionEyebrow(title: title, color: DishTheme.primary)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Calm 10-foot empty state card with optional primary CTA button.
package struct TVEmptyStateCard: View {
    let symbol: String
    let title: String
    let bodyText: String
    let actionTitle: String?
    let actionIdentifier: String?
    let action: (@MainActor () -> Void)?

    package init(
        symbol: String,
        title: String,
        bodyText: String,
        actionTitle: String? = nil,
        actionIdentifier: String? = nil,
        action: (@MainActor () -> Void)? = nil
    ) {
        self.symbol = symbol
        self.title = title
        self.bodyText = bodyText
        self.actionTitle = actionTitle
        self.actionIdentifier = actionIdentifier
        self.action = action
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s6) {
            Image(systemName: symbol)
                .font(DishFont.title)
                .foregroundStyle(DishTheme.primary)
            Text(title)
                .font(DishFont.title)
                .foregroundStyle(DishTheme.onSurface)
            Text(bodyText)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.muted)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(TVActionButtonStyle(emphasis: .filled))
                    .accessibilityIdentifier(actionIdentifier ?? "tv.emptyState.action")
            }
        }
        .padding(DishSpace.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.contrastStroke)
        )
    }
}

/// Non-blocking 10-foot bottom toast banner (`{Controller} bound to {PC}` + `Undo`).
package struct TVToastBanner: View {
    let toast: TVToastMessage
    let onUndo: @MainActor ([String]) -> Void
    let onDismiss: @MainActor () -> Void

    package var body: some View {
        HStack(spacing: DishSpace.s6) {
            Image(systemName: DishSymbol.check)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.success)
            Text(toast.message)
                .font(DishFont.subheadline)
                .foregroundStyle(DishTheme.onSurface)
            if let undoTitle = toast.undoTitle, !toast.undoSlotIds.isEmpty {
                Button(undoTitle) { onUndo(toast.undoSlotIds) }
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
            }
            Button(action: onDismiss) {
                Image(systemName: DishSymbol.close)
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            .accessibilityLabel(Text(L10n.app.dismissAction))
        }
        .padding(.horizontal, DishSpace.s8)
        .padding(.vertical, DishSpace.s4)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.floatingRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TVMetrics.floatingRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
        )
        .accessibilityIdentifier("tv.toast")
    }
}

/// Overscan safe padding matching `D-97` (`90 pt` horizontal × `60 pt` vertical).
package extension View {
    func tvOverscanSafeArea() -> some View {
        padding(.horizontal, TVMetrics.safeX)
            .padding(.vertical, TVMetrics.safeY)
    }
}
