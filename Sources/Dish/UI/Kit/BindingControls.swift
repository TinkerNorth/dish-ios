// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// Full-width clickable card row with explicit fixed-width trailing checkmark
/// so toggling selection causes zero horizontal text jitter (D-82).
struct SelectableOptionRow<Content: View>: View {
    let selected: Bool
    var disabled = false
    let action: @MainActor () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            HStack(spacing: DishSpace.s4) {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                checkmarkSlot
                    .frame(width: DishSize.carryMark, height: DishSize.carryMark)
            }
            .padding(.horizontal, DishSpace.s6)
            .padding(.vertical, DishSpace.s5)
        }
        .buttonStyle(SelectionCardStyle(selected: selected))
        .disabled(disabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var checkmarkSlot: some View {
        if selected {
            Image(systemName: "checkmark")
                .font(DishFont.detail.weight(.semibold))
                .foregroundStyle(DishTheme.primary)
        }
    }
}

/// Interactive bordered selection card style: distinct primary fill and 1.5 pt
/// accent stroke when selected; idle cards wear 1 pt contrast stroke (D-82).
struct SelectionCardStyle: ButtonStyle {
    let selected: Bool

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: DishSize.selectionCorner, style: .continuous)
        configuration.label
            .background(
                ZStack {
                    shape.fill(DishTheme.surface)
                    shape.fill(DishTheme.primaryFill).opacity(layerOpacity(shown: selected))
                    shape.fill(DishTheme.pressWash).opacity(layerOpacity(shown: configuration.isPressed))
                }
            )
            .overlay(
                shape.strokeBorder(
                    selected ? DishTheme.primary : DishTheme.outlineStrong,
                    lineWidth: selected ? DishSize.selectionStroke : DishSize.contrastStroke
                )
            )
            .opacity(controlOpacity(enabled: isEnabled))
            .scaleEffect(pressedScale(pressed: configuration.isPressed))
            .animation(pressAnimation(pressed: configuration.isPressed), value: configuration.isPressed)
            .contentShape(shape)
            .hoverEffect(.highlight)
    }
}

/// Flat, non-interactive read-only badge for "What reaches your game" (D-82):
/// visually distinct from interactive selection rows (6 pt chip, zero border/checkmark).
struct CapabilityChipBadge: View {
    let title: String
    let statusText: String
    let detailText: String?
    let statusColor: Color
    let fillColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            HStack(spacing: DishSpace.s2) {
                StatusDot(color: statusColor)
                Text(title)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.onSurface)
                Text(statusText)
                    .font(DishFont.caption)
                    .foregroundStyle(statusColor)
            }
            if let detailText {
                Text(detailText)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
            }
        }
        .padding(.horizontal, DishSpace.s4)
        .padding(.vertical, DishSpace.s2)
        .background(fillColor, in: RoundedRectangle(cornerRadius: DishSize.chipCorner, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Zero-GeometryReader wrapping chip flow layout for capability preview badges.
struct DishFlowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    init(horizontalSpacing: CGFloat = DishSpace.s3, verticalSpacing: CGFloat = DishSpace.s3) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        for size in sizes {
            if x > 0, x + size.width > maxWidth {
                totalWidth = max(totalWidth, x - horizontalSpacing)
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        totalWidth = max(totalWidth, max(0, x - horizontalSpacing))
        return CGSize(width: proposal.width ?? totalWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Pinned floating bottom draft footer on `EditBindingPage` (D-82, D-88):
/// renders floating chrome with `Cancel`/`Discard`, optional `Unbind`, and filled `Bind`/`Apply`.
struct BindingDraftFooterState: Equatable {
    let discardTitle: String?
    let unbindTitle: String?
    let applyTitle: String
    let canApply: Bool
    let applying: Bool

    init(
        discardTitle: String?,
        unbindTitle: String? = nil,
        applyTitle: String,
        canApply: Bool,
        applying: Bool
    ) {
        self.discardTitle = discardTitle
        self.unbindTitle = unbindTitle
        self.applyTitle = applyTitle
        self.canApply = canApply
        self.applying = applying
    }
}

struct BindingDraftFooter: View {
    let state: BindingDraftFooterState
    let discard: @MainActor () -> Void
    var unbind: (@MainActor () -> Void)?
    let apply: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        footerButtons
            .padding(.horizontal, DishSpace.s6)
            .padding(.vertical, DishSpace.s4)
            .frame(maxWidth: DishSize.floatingBarMaxWidth)
            .background(
                RoundedRectangle(cornerRadius: DishSize.floatingCorner, style: .continuous)
                    .fill(DishTheme.surfaceFloating)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.floatingCorner, style: .continuous)
                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
            )
            .shadow(
                color: DishTheme.floatingShadow.color,
                radius: DishTheme.floatingShadow.blur / 2,
                x: DishTheme.floatingShadow.x,
                y: DishTheme.floatingShadow.y
            )
            .padding(.horizontal, DishSpace.page)
            .padding(.bottom, DishSpace.s3)
    }

    @ViewBuilder private var footerButtons: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: DishSpace.s3) {
                applyButton
                if let discardTitle = state.discardTitle {
                    Button(discardTitle, action: discard)
                        .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                        .disabled(state.applying)
                }
                if let unbindTitle = state.unbindTitle, let unbind {
                    Button(unbindTitle, role: .destructive, action: unbind)
                        .buttonStyle(DishFixButtonStyle(tint: DishTheme.error))
                        .disabled(state.applying)
                }
            }
        } else {
            VStack(spacing: DishSpace.s2) {
                HStack(spacing: DishSpace.s4) {
                    if let discardTitle = state.discardTitle {
                        Button(discardTitle, action: discard)
                            .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                            .disabled(state.applying)
                    }
                    applyButton
                }
                if let unbindTitle = state.unbindTitle, let unbind {
                    Button(unbindTitle, role: .destructive, action: unbind)
                        .buttonStyle(DishFixButtonStyle(tint: DishTheme.error))
                        .disabled(state.applying)
                }
            }
        }
    }

    private var applyButton: some View {
        Button(state.applyTitle, action: apply)
            .buttonStyle(DishCardActionStyle(emphasis: .prominent))
            .disabled(!state.canApply)
    }
}
