// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Top-center transient banner view rendered inside Apple TV's `90 × 60 pt` safe area.
package struct TVPlayBannerOverlay: View {
    private enum BannerAction: Hashable {
        case forceClose
        case diagnosticFix
        case dismiss
    }

    let banner: TVPlayBannerItem
    let onForceClose: @MainActor () -> Void
    let onApplyFix: @MainActor (StreamDiagnosticFix) -> Void
    let onDismiss: @MainActor () -> Void

    @FocusState private var focusedAction: BannerAction?
    private let words = L10n.app

    package var body: some View {
        VStack {
            HStack(spacing: DishSpace.s5) {
                Text(banner.text)
                    .font(DishFont.subheadline)
                    .foregroundStyle(banner.textColor)
                if banner.showForceClose {
                    Button(words.forceCloseAction, action: onForceClose)
                        .buttonStyle(TVActionButtonStyle(emphasis: .destructive, compact: true))
                        .focused($focusedAction, equals: .forceClose)
                        .accessibilityIdentifier("play.banner.forceClose")
                }
                if let fix = banner.diagnosticFix {
                    Button(tvDiagnosticFixCopy(fix).actionTitle) { onApplyFix(fix) }
                        .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                        .focused($focusedAction, equals: .diagnosticFix)
                        .accessibilityIdentifier("play.banner.diagnosticFix")
                }
                if banner.dismissible {
                    Button(words.dismissAction, action: onDismiss)
                        .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                        .focused($focusedAction, equals: .dismiss)
                        .accessibilityIdentifier("play.banner.dismiss")
                }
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
            .focusSection()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("play.statusBanner")
            Spacer(minLength: 0)
        }
        .tvOverscanSafeArea()
        .onAppear(perform: focusPrimaryAction)
        .onChange(of: banner.isActionable) { _, _ in focusPrimaryAction() }
    }

    private func focusPrimaryAction() {
        if banner.showForceClose {
            focusedAction = .forceClose
        } else if banner.diagnosticFix != nil {
            focusedAction = .diagnosticFix
        } else if banner.dismissible {
            focusedAction = .dismiss
        }
    }
}
