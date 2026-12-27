// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// Zero-browser Apple TV QR link modal (`D-97`): renders any external URL
/// locally with CoreImage `CIQRCodeGenerator` (zero network calls) so users
/// scan with their phone instead of hitting a broken tvOS `openURL`.
package struct TVLinkQRModal: View {
    let link: PageLink
    let onDismiss: @MainActor () -> Void

    private let words = L10n.app

    package init(link: PageLink, onDismiss: @escaping @MainActor () -> Void) {
        self.link = link
        self.onDismiss = onDismiss
    }

    package var body: some View {
        let urlText = link.url?.absoluteString ?? ""
        let qrImage = TVQRCodeGenerator.generate(from: urlText, scale: 12)
        VStack(spacing: DishSpace.s8) {
            Text(link.title)
                .font(DishFont.title)
                .foregroundStyle(DishTheme.onSurface)
                .accessibilityIdentifier("tv.qrModal.title")
            Text(words.tvScanQrLinkBody)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.muted)
                .multilineTextAlignment(.center)
            if let qrImage {
                Image(decorative: qrImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: TVMetrics.drawerWidth, height: TVMetrics.drawerWidth)
                    .padding(DishSpace.s6)
                    .background(
                        RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                            .fill(DishTheme.onSurface)
                    )
                    .accessibilityIdentifier("tv.qrModal.image")
            }
            Text(urlText)
                .font(DishFont.mono)
                .foregroundStyle(DishTheme.primary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("tv.qrModal.url")
            Button(words.done, action: onDismiss)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled))
                .accessibilityIdentifier("tv.qrModal.done")
        }
        .tvOverscanSafeArea()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DishTheme.background.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.qrModal")
    }
}
