// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreGraphics
import SwiftUI

/// Theme-invariant QR code surface (`DRIFT-016`): always renders black QR
/// modules over pure `#FFFFFF` (`DishTheme.qrQuietZone`) regardless of tvOS/iOS
/// Light or Dark appearance so cameras scan reliably in every room.
package struct DishQRCodeSurface: View {
    package let image: CGImage
    package let size: CGFloat
    package let padding: CGFloat
    package let cornerRadius: CGFloat

    package init(image: CGImage, size: CGFloat, padding: CGFloat, cornerRadius: CGFloat) {
        self.image = image
        self.size = size
        self.padding = padding
        self.cornerRadius = cornerRadius
    }

    package var body: some View {
        Image(decorative: image, scale: 1.0)
            .interpolation(.none)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(DishTheme.qrQuietZone)
            )
    }
}
