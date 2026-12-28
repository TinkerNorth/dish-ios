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
/// Apple TV (`D-104`). Renders cached `CGImage` smoothly on arrival and displays
/// `placeholder` cleanly whenever no offline artwork is available (never broken
/// icons or permanent spinners).
package struct DishArtworkView<Placeholder: View>: View {
    let request: AppArtworkRequest?
    let contentMode: ContentMode
    let fetch: DishArtworkFetcher
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var loadedImage: CGImage?
    @State private var loadedKey: AppArtworkRequest?

    package init(
        request: AppArtworkRequest?,
        contentMode: ContentMode = .fill,
        fetch: @escaping DishArtworkFetcher,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.request = request
        self.contentMode = contentMode
        self.fetch = fetch
        self.placeholder = placeholder
    }

    package var body: some View {
        ZStack {
            placeholder()
            if let loadedImage, loadedKey == request {
                Image(decorative: loadedImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            }
        }
        .animation(DishMotion.pressOut, value: loadedKey)
        .task(id: request) {
            await loadIfNeeded()
        }
    }

    private func loadIfNeeded() async {
        guard let request else {
            loadedImage = nil
            loadedKey = nil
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
    }
}

/// Deterministic D-104 typographic poster fallback drawn on `DishTheme.surfaceDim`
/// with a centered monogram or symbol and crisp legibility whenever an app has
/// no offline cover image on disk.
package struct DishArtworkFallbackTile: View {
    let title: String
    let symbol: String
    let isBigPicture: Bool
    let sourceBadge: String?

    package init(
        title: String,
        symbol: String,
        isBigPicture: Bool = false,
        sourceBadge: String? = nil
    ) {
        self.title = title
        self.symbol = symbol
        self.isBigPicture = isBigPicture
        self.sourceBadge = sourceBadge
    }

    package var body: some View {
        ZStack {
            DishTheme.surfaceDim
            VStack(spacing: DishSpace.s3) {
                if isBigPicture {
                    DishImage.appBigPicture
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: DishSize.featureSymbol, height: DishSize.featureSymbol)
                        .foregroundStyle(DishTheme.brandGlyph)
                } else {
                    Text(artworkMonogram(for: title))
                        .font(DishFont.title)
                        .foregroundStyle(DishTheme.brandGlyph)
                }
                if let sourceBadge, !sourceBadge.isEmpty {
                    Text(sourceBadge)
                        .font(DishFont.caption)
                        .foregroundStyle(DishTheme.muted)
                        .lineLimit(1)
                }
            }
            .padding(DishSpace.s4)
        }
    }
}
