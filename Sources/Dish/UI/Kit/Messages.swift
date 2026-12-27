// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// Visual tone for Dish 1.0 message components (D-71).
enum MessageTone: Equatable {
    case info
    case warning
    case error
    case success

    var ink: Color {
        switch self {
        case .info: DishTheme.primary
        case .warning: DishTheme.warning
        case .error: DishTheme.error
        case .success: DishTheme.success
        }
    }

    var fill: Color {
        switch self {
        case .info: DishTheme.surfaceDim
        case .warning: DishTheme.warningFill
        case .error: DishTheme.errorDim
        case .success: DishTheme.successFill
        }
    }

    var symbol: String {
        switch self {
        case .info: DishSymbol.info
        case .warning: DishSymbol.warning
        case .error: DishSymbol.error
        case .success: DishSymbol.check
        }
    }
}

/// Tier 1 (D-71): full-section or full-page blocker (Local Network denied, offline).
struct BlockerCard: View {
    let symbol: String
    let title: String
    let bodyText: String
    let actionTitle: String?
    let caption: String?
    let action: (@MainActor () -> Void)?
    let secondaryTitle: String?
    let secondaryAction: (@MainActor () -> Void)?

    init(
        symbol: String,
        title: String,
        bodyText: String,
        actionTitle: String?,
        caption: String?,
        action: (@MainActor () -> Void)?,
        secondaryTitle: String? = nil,
        secondaryAction: (@MainActor () -> Void)? = nil
    ) {
        self.symbol = symbol
        self.title = title
        self.bodyText = bodyText
        self.actionTitle = actionTitle
        self.caption = caption
        self.action = action
        self.secondaryTitle = secondaryTitle
        self.secondaryAction = secondaryAction
    }

    var body: some View {
        VStack(spacing: DishSpace.s6) {
            RowGlyph(symbol: symbol, tint: DishTheme.warning, fill: DishTheme.warningFill)
            Text(title)
                .font(DishFont.title)
                .foregroundStyle(DishTheme.onSurface)
                .multilineTextAlignment(.center)
            Text(bodyText)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.muted)
                .multilineTextAlignment(.center)
            if actionTitle != nil || secondaryTitle != nil {
                VStack(spacing: DishSpace.s4) {
                    if let actionTitle, let action {
                        Button(actionTitle, action: action)
                            .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                    }
                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle, action: secondaryAction)
                            .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                    }
                }
            }
            if let caption {
                Text(caption)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(DishSpace.cardInset)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
        )
    }
}

/// Tier 2 (D-71): persistent inline error or warning banner (UIPI pointer refused,
/// offline/cellular network banner, binding apply failure).
struct ErrorBanner: View {
    let tone: MessageTone
    let title: String
    let detail: String?
    let actionTitle: String?
    let action: (@MainActor () -> Void)?

    init(
        tone: MessageTone = .error,
        title: String,
        detail: String? = nil,
        actionTitle: String? = nil,
        action: (@MainActor () -> Void)? = nil
    ) {
        self.tone = tone
        self.title = title
        self.detail = detail
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        HStack(alignment: .top, spacing: DishSpace.s6) {
            Image(systemName: tone.symbol)
                .font(DishFont.headline)
                .foregroundStyle(tone.ink)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(title)
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.onSurface)
                if let detail {
                    Text(detail)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
            Spacer(minLength: DishSpace.s4)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(DishFixButtonStyle(tint: tone.ink))
            }
        }
        .padding(DishSpace.s6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous).fill(tone.fill))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
        )
        .accessibilityElement(children: .combine)
    }
}

/// Tier 3 (D-71): calm inline callout (3-wrong-PIN rotation hint, informational note).
struct Callout: View {
    let tone: MessageTone
    let text: String

    init(tone: MessageTone = .info, text: String) {
        self.tone = tone
        self.text = text
    }

    var body: some View {
        HStack(alignment: .top, spacing: DishSpace.s4) {
            Image(systemName: tone.symbol)
                .font(DishFont.detail)
                .foregroundStyle(tone.ink)
                .accessibilityHidden(true)
            Text(text)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.onSurface)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous).fill(tone.fill))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.contrastStroke)
        )
        .accessibilityElement(children: .combine)
    }
}

/// Tier 4 (D-71): transient floating notification toast with optional Undo action.
struct NotificationToastHost: View {
    let toast: ToastMessage?
    let onUndo: @MainActor (ToastMessage) -> Void
    let onDismiss: @MainActor () -> Void

    var body: some View {
        if let toast {
            HStack(spacing: DishSpace.s6) {
                Image(systemName: toast.tone == .success ? DishSymbol.check : DishSymbol.info)
                    .font(DishFont.headline)
                    .foregroundStyle(toast.tone == .success ? DishTheme.success : DishTheme.muted)
                Text(toast.message)
                    .font(DishFont.subheadline)
                    .foregroundStyle(DishTheme.onSurface)
                    .lineLimit(2)
                Spacer(minLength: DishSpace.s4)
                if let actionTitle = toast.actionTitle {
                    Button(actionTitle) { onUndo(toast) }
                        .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
                }
            }
            .padding(.horizontal, DishSpace.s8)
            .padding(.vertical, DishSpace.s5)
            .frame(maxWidth: DishSize.sheetMaxWidth)
            .background(RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous).fill(DishTheme.surfaceFloating))
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous)
                    .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
            )
            .shadow(
                color: DishTheme.floatingShadow.color,
                radius: DishTheme.floatingShadow.blur / 2,
                x: DishTheme.floatingShadow.x,
                y: DishTheme.floatingShadow.y
            )
            .padding(.horizontal, DishSpace.page)
            .padding(.top, DishSpace.s4)
            .onTapGesture(perform: onDismiss)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// Modal apply-in-progress overlay for the binding editor (D-70, D-71).
struct ApplyOverlay: View {
    let title: String
    let cancelTitle: String
    let cancel: @MainActor () -> Void

    var body: some View {
        ZStack {
            DishTheme.scrim.ignoresSafeArea()
            VStack(spacing: DishSpace.s6) {
                ProgressView()
                Text(title)
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.onSurface)
                    .multilineTextAlignment(.center)
                Button(cancelTitle, action: cancel)
                    .buttonStyle(DishCardActionStyle(emphasis: .tonal))
            }
            .padding(DishSpace.s12)
            .frame(maxWidth: DishSize.iPadHomeColumn)
            .background(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous).fill(DishTheme.surface))
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.contrastStroke)
            )
            .padding(DishSpace.page)
        }
    }
}
