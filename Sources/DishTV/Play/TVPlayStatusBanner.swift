// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Priority transient non-blocking status & diagnostic banner over live video
/// on Apple TV (`D-96`, `D-102`).
package struct TVPlayBannerItem {
    package let text: String
    package let textColor: Color
    package let showForceClose: Bool
    package let diagnosticFix: StreamDiagnosticFix?
    package let dismissible: Bool

    package var isActionable: Bool {
        showForceClose || diagnosticFix != nil || dismissible
    }
}

package func tvPlayStatusBanner(screenPlay: ScreenPlayFacts, words: L10n = .app) -> TVPlayBannerItem? {
    if let status = screenPlay.pictureStatus {
        return bannerForStatus(status, screenPlay: screenPlay, words: words)
    }
    if let fix = screenPlay.pictureDiagnosticFix {
        let copy = tvDiagnosticFixCopy(fix, words: words)
        return TVPlayBannerItem(
            text: copy.message,
            textColor: DishTheme.warning,
            showForceClose: false,
            diagnosticFix: fix,
            dismissible: false
        )
    }
    return nil
}

package func tvForceCloseAppId(_ screenPlay: ScreenPlayFacts) -> String? {
    guard !screenPlay.pictureAppIsDesktop,
          let appId = screenPlay.pictureStillRunningAppId ?? screenPlay.pictureAppId,
          appId != ScreenDecisions.desktopAppId else { return nil }
    return appId
}

package func tvForceCloseAppName(_ screenPlay: ScreenPlayFacts, words: L10n = .app) -> String {
    screenPlay.pictureStillRunningAppName ?? screenPlay.pictureAppName ?? words.appStillRunning
}

private func bannerForStatus(_ status: PicturePillStatus, screenPlay: ScreenPlayFacts, words: L10n) -> TVPlayBannerItem {
    switch status {
    case .starting:
        return simpleBanner(words.screenStarting, color: DishTheme.onSurface)
    case .applying:
        return simpleBanner(words.applyingStatus, color: DishTheme.onSurface)
    case .switching:
        return simpleBanner(words.switchingStatus, color: DishTheme.onSurface)
    case .stoppedResponding:
        return simpleBanner(words.stoppedResponding, color: DishTheme.warning)
    case .screenNotAvailable:
        return simpleBanner(words.screenNotAvailable, color: DishTheme.warning)
    case .closing:
        return simpleBanner(words.appClosing, color: DishTheme.onSurface)
    case .stillRunning:
        let name = tvForceCloseAppName(screenPlay, words: words)
        return TVPlayBannerItem(
            text: words.appIsStillRunning(name),
            textColor: DishTheme.warning,
            showForceClose: tvForceCloseAppId(screenPlay) != nil,
            diagnosticFix: nil,
            dismissible: true
        )
    case .couldntPlaySound:
        return simpleBanner(words.couldntPlayTheSound, color: DishTheme.muted)
    case .soundOff:
        return simpleBanner(words.soundOff, color: DishTheme.muted)
    }
}

private func simpleBanner(_ text: String, color: Color) -> TVPlayBannerItem {
    TVPlayBannerItem(text: text, textColor: color, showForceClose: false, diagnosticFix: nil, dismissible: false)
}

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
