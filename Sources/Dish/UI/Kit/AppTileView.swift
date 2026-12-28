// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// Renders the Dish-owned glyph for a PC app (Desktop, Steam Big Picture,
/// Playnite, unknown app, or All apps).
struct AppGlyphView: View {
    let icon: AppTileIcon
    let color: Color

    var body: some View {
        switch icon {
        case let .symbol(name):
            Image(systemName: name)
                .resizable()
                .scaledToFit()
                .frame(width: DishSize.appTileGlyph, height: DishSize.appTileGlyph)
                .foregroundStyle(color)
        case .bigPicture:
            DishImage.appBigPicture
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: DishSize.appTileGlyph, height: DishSize.appTileGlyph)
                .foregroundStyle(color)
        }
    }
}

/// D-91 app tile in a Play card's app row: glyph over 2-line name, running
/// green dot in the top corner, selected `primaryFill` + `16 × 3` foot bar,
/// Increase Contrast 1 pt inner border, and stacked full-width rows at
/// accessibility Dynamic Type sizes.
struct AppTileView: View, Equatable {
    let state: AppTileState
    let stacked: Bool
    var fetchArt: DishArtworkFetcher = noOpArtworkFetcher
    let perform: @MainActor (PlayCardAction) -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hasLoadedArt = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state == rhs.state && lhs.stacked == rhs.stacked
    }

    private var tileFill: Color {
        if !state.enabled {
            return DishTheme.disabledFill
        }
        return state.selected ? DishTheme.primaryFill : DishTheme.surfaceDim
    }

    private var glyphColor: Color {
        if !state.enabled {
            return DishTheme.disabled
        }
        return state.selected ? DishTheme.onPrimaryFill : DishTheme.brandGlyph
    }

    private var nameColor: Color {
        if !state.enabled {
            return DishTheme.disabled
        }
        if !stacked, hasLoadedArt {
            return DishTheme.artOnScrim
        }
        return state.selected ? DishTheme.onPrimaryFill : DishTheme.onSurface
    }

    private var barColor: Color {
        state.enabled ? DishTheme.primary : DishTheme.disabled
    }

    private var contrastStrokeColor: Color? {
        guard contrast == .increased else { return nil }
        return state.enabled ? DishTheme.outlineStrong : DishTheme.disabled
    }

    var body: some View {
        Button { perform(state.action) } label: {
            Group {
                if stacked {
                    stackedLayout
                } else {
                    gridLayout
                }
            }
            .frame(maxWidth: .infinity, minHeight: DishSize.appTileHeight, maxHeight: .infinity)
            .background { tileBackground }
            .clipShape(RoundedRectangle(cornerRadius: DishSize.rowGlyphCorner, style: .continuous))
            .overlay {
                if let stroke = contrastStrokeColor {
                    RoundedRectangle(cornerRadius: DishSize.rowGlyphCorner, style: .continuous)
                        .strokeBorder(stroke, lineWidth: DishSize.contrastStroke)
                }
            }
            .overlay(alignment: .bottom) {
                if !stacked, state.selected {
                    Capsule()
                        .fill(barColor)
                        .frame(width: DishSize.appTileBarWidth, height: DishSize.appTileBarHeight)
                        .padding(.bottom, DishSpace.s1)
                }
            }
            .overlay(alignment: .leading) {
                if stacked, state.selected {
                    Capsule()
                        .fill(barColor)
                        .frame(width: DishSize.appRowBarWidth, height: DishSize.appRowBarHeight)
                        .padding(.leading, DishSpace.s1)
                }
            }
        }
        .buttonStyle(PressStyle(surface: RoundedRectangle(cornerRadius: DishSize.rowGlyphCorner, style: .continuous)))
        .modifier(CardContextMenu(state: state.menu, perform: perform))
        .disabled(!state.enabled)
        .accessibilityLabel(Text(state.accessibilityLabel))
        .accessibilityValue(Text(state.accessibilityValue ?? ""))
        .accessibilityHint(Text(state.accessibilityHint ?? ""))
        .accessibilityAddTraits(state.selected ? .isSelected : [])
    }

    @ViewBuilder private var tileBackground: some View {
        if !stacked, let artworkRequest = state.artworkRequest {
            ZStack {
                DishArtworkView(
                    request: artworkRequest,
                    contentMode: .fill,
                    fetch: fetchArt,
                    onArtLoaded: { hasLoadedArt = $0 }
                ) {
                    tileFill
                }
                if hasLoadedArt {
                    LinearGradient(
                        colors: [.clear, DishTheme.artScrim],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
        } else {
            tileFill
        }
    }

    private var gridLayout: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: DishSpace.s1) {
                AppGlyphView(icon: state.icon, color: glyphColor)
                tileNameLabel
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, DishSpace.s2)
            .padding(.top, DishSpace.s3)
            .padding(.bottom, DishSpace.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if state.running {
                StatusDot(color: DishTheme.success)
                    .padding(.top, DishSpace.s2)
                    .padding(.trailing, DishSpace.s2)
                    .accessibilityHidden(true)
            }
        }
    }

    private var stackedLayout: some View {
        HStack(spacing: DishSpace.s4) {
            if let artworkRequest = state.artworkRequest {
                DishArtworkView(request: artworkRequest, contentMode: .fill, fetch: fetchArt) {
                    AppGlyphView(icon: state.icon, color: glyphColor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(DishTheme.surfaceDim)
                }
                .frame(width: DishSize.rowGlyph, height: DishSize.rowGlyph)
                .clipShape(RoundedRectangle(cornerRadius: DishSize.chipCorner, style: .continuous))
            } else {
                AppGlyphView(icon: state.icon, color: glyphColor)
            }
            tileNameLabel
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if state.running {
                StatusDot(color: DishTheme.success)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, DishSpace.s5)
        .padding(.vertical, DishSpace.s3)
    }

    @ViewBuilder private var tileNameLabel: some View {
        if state.isKnownName {
            Text(state.name)
                .font(DishFont.caption)
                .foregroundStyle(nameColor)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(state.name)
                .font(DishFont.caption)
                .foregroundStyle(nameColor)
                .lineLimit(2)
                .truncationMode(.tail)
        }
    }
}
