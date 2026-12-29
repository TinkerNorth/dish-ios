// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreGraphics
import DishCore
import DishEngine
import SwiftUI

/// Descriptor identifying one offline game artwork asset to load through
/// `AppArtworkCache` (`D-104`).
package struct AppArtworkRequest: Equatable, Hashable, Sendable {
    package let pcId: String
    package let appId: String
    package let kind: AppArtKind
    package let etag: String?
    package let maxPixelSize: Int

    package init(
        pcId: String,
        appId: String,
        kind: AppArtKind = .cover,
        etag: String? = nil,
        maxPixelSize: Int = 480
    ) {
        self.pcId = pcId
        self.appId = appId
        self.kind = kind
        self.etag = etag
        self.maxPixelSize = maxPixelSize
    }
}

/// Asynchronous artwork loader closure shared across `Dish`, `DishSharedUI`,
/// and `DishTV` without requiring `Dish/UI/Kit` to import `DishEngine`.
package typealias DishArtworkFetcher = @MainActor @Sendable (AppArtworkRequest, String?) async -> AppArtworkFetchResult

/// Inert artwork fetcher for previews and tests.
package let noOpArtworkFetcher: DishArtworkFetcher = { _, _ in AppArtworkFetchResult() }

/// Asynchronous authenticated artwork loader view shared across iOS, iPadOS, and
/// Apple TV (`D-104`). Enforces `.clipped()` so `.fill` images never bleed past
/// bounds, supports portrait-in-landscape ambient-blur framing, and reports
/// load status via `onArtLoaded` so light-mode tiles never draw white text on grey.
package struct DishArtworkView<Placeholder: View>: View {
    let request: AppArtworkRequest?
    let contentMode: ContentMode
    let fetch: DishArtworkFetcher
    var onArtLoaded: ((Bool) -> Void)?
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var loadedImage: CGImage?
    @State private var loadedKey: AppArtworkRequest?

    package init(
        request: AppArtworkRequest?,
        contentMode: ContentMode = .fill,
        fetch: @escaping DishArtworkFetcher,
        onArtLoaded: ((Bool) -> Void)? = nil,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.request = request
        self.contentMode = contentMode
        self.fetch = fetch
        self.onArtLoaded = onArtLoaded
        self.placeholder = placeholder
    }

    package var body: some View {
        ZStack {
            placeholder()
            if let loadedImage, loadedKey == request {
                DishFramedArtworkImage(image: loadedImage, contentMode: contentMode)
                    .transition(.opacity)
            }
        }
        .clipped()
        .animation(DishMotion.pressOut, value: loadedKey)
        .task(id: request) {
            await loadIfNeeded()
        }
    }

    private func loadIfNeeded() async {
        guard let request else {
            loadedImage = nil
            loadedKey = nil
            onArtLoaded?(false)
            return
        }
        let fetcher = fetch
        let cgImage = await AppArtworkCache.shared.image(
            pcId: request.pcId,
            appId: request.appId,
            kind: request.kind,
            etag: request.etag,
            maxPixelSize: request.maxPixelSize
        ) { ifNoneMatch in
            await fetcher(request, ifNoneMatch)
        }
        guard !Task.isCancelled else { return }
        loadedImage = cgImage
        loadedKey = cgImage == nil ? nil : request
        onArtLoaded?(cgImage != nil)
    }
}

/// Renders a loaded `CGImage` inside its exact container bounds; automatically
/// applies ambient-blur framing when a portrait cover (`aspect < 0.85`) is drawn
/// in a wide landscape slot (`width > height * 1.15`) so artwork is never decapitated.
private struct DishFramedArtworkImage: View {
    let image: CGImage
    let contentMode: ContentMode

    var body: some View {
        GeometryReader { proxy in
            let containerW = max(proxy.size.width, 1)
            let containerH = max(proxy.size.height, 1)
            let imgAspect = CGFloat(image.width) / CGFloat(max(image.height, 1))
            let boxAspect = containerW / containerH
            let needsAmbientBlur = contentMode == .fill && imgAspect < 0.85 && boxAspect > 1.15
            ZStack {
                if needsAmbientBlur {
                    Image(decorative: image, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: containerW, height: containerH)
                        .blur(radius: DishSpace.s8)
                        .clipped()
                    Image(decorative: image, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: containerW, height: containerH)
                } else {
                    Image(decorative: image, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: containerW, height: containerH)
                        .clipped()
                }
            }
        }
    }
}

/// Deterministic D-104 typographic poster fallback using the canonical 64-bit
/// unsigned ASCII-lowercase FNV-1a `DishFallbackPalette.stops` gradient (falling
/// back to solid `DishTheme.surface` + `outlineStrong` under Increase Contrast).
package struct DishArtworkFallbackTile: View {
    let appId: String?
    let title: String
    let symbol: String
    let isBigPicture: Bool
    let sourceBadge: String?

    @Environment(\.colorSchemeContrast) private var contrast

    package init(
        appId: String? = nil,
        title: String,
        symbol: String,
        isBigPicture: Bool = false,
        sourceBadge: String? = nil
    ) {
        self.appId = appId
        self.title = title
        self.symbol = symbol
        self.isBigPicture = isBigPicture
        self.sourceBadge = sourceBadge
    }

    package var body: some View {
        let stop = DishTheme.fallbackStop(for: DishFallbackArtHash.paletteIndex(for: appId ?? title))
        let monogramInk = contrast == .increased ? DishTheme.onSurface : DishTheme.artOnScrim
        ZStack {
            if contrast == .increased {
                DishTheme.surface
            } else {
                LinearGradient(
                    colors: [stop.start, stop.end],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            VStack(spacing: DishSpace.s3) {
                if isBigPicture {
                    DishImage.appBigPicture
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: DishSize.featureSymbol, height: DishSize.featureSymbol)
                        .foregroundStyle(monogramInk)
                } else {
                    Text(artworkMonogram(for: title))
                        .font(DishFont.title)
                        .foregroundStyle(monogramInk)
                }
                if let sourceBadge, !sourceBadge.isEmpty {
                    Text(sourceBadge)
                        .font(DishFont.caption)
                        .foregroundStyle(monogramInk)
                        .lineLimit(1)
                }
            }
            .padding(DishSpace.s4)
        }
        .overlay {
            if contrast == .increased {
                Rectangle()
                    .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
            }
        }
    }
}
