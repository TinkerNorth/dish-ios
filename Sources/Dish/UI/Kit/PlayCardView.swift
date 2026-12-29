// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// Fluid D-91 Play card on Home (`A1–A33`): PC header, now-before-then status
/// line (with muted `Sound off` suffix when silent everywhere), 1–3 equal-third
/// app tiles (or stacked rows at accessibility Dynamic Type sizes), collapsible
/// action bar (`Sound here` + `Stop`, or PC fix), and `.contextMenu`.
struct PlayCardView: View, Equatable {
    let state: PlayCardState
    var fetchArt: DishArtworkFetcher = noOpArtworkFetcher
    let act: @MainActor (PlayCardAction) -> Void

    @Environment(\.cardZoomNamespace) private var zoomNamespace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state == rhs.state
    }

    private var hasActionBar: Bool {
        state.primaryButton != nil || state.soundButton != nil || state.secondaryButton != nil
    }

    private var actionBarCount: Int {
        (state.primaryButton != nil ? 1 : 0)
            + (state.soundButton != nil ? 1 : 0)
            + (state.secondaryButton != nil ? 1 : 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            headerButton
            statusRow
            if let pill = state.destinationPill {
                destinationPillView(pill)
            }
            if let banner = state.castBanner {
                castBannerView(banner)
            }
            appRow
            if hasActionBar {
                actionBar
                    .padding(.top, DishSpace.s2)
            }
        }
        .padding(DishSpace.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                .fill(DishTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.cardHairline)
        )
        .modifier(CardContextMenu(state: state.menu, perform: act))
        .modifier(PlayCardZoomSourceModifier(page: state.page, namespace: zoomNamespace))
    }

    private var headerButton: some View {
        Button { act(.openPcDetail(id: state.id)) } label: {
            HStack(alignment: .top, spacing: DishSpace.s6) {
                RowGlyph(symbol: state.symbol)
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(state.name)
                        .font(DishFont.mono)
                        .foregroundStyle(DishTheme.onSurface)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !state.detail.isEmpty {
                        Text(state.detail)
                            .font(DishFont.monoDetail)
                            .foregroundStyle(DishTheme.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                    .padding(.top, DishSpace.s2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.card)
        .accessibilityLabel(Text(state.headerAccessibilityLabel))
        .accessibilityIdentifier("home.play.\(state.id)")
    }

    private var statusRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: DishSpace.s4) {
            StatusMarkView(mark: state.status.mark)
            if let suffix = state.status.soundOffSuffix {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DishSpace.s1) {
                        Text(state.status.text)
                            .font(DishFont.body)
                            .foregroundStyle(state.status.textColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(lineSeparator + suffix)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.muted)
                            .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(state.status.text)
                            .font(DishFont.body)
                            .foregroundStyle(state.status.textColor)
                        Text(suffix)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(state.status.text)
                    .font(DishFont.body)
                    .foregroundStyle(state.status.textColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func destinationPillView(_ pill: PlayCardDestinationPillState) -> some View {
        Button { act(pill.action) } label: {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: pill.symbol)
                    .font(DishFont.detail)
                Text(pill.title)
                    .font(DishFont.detail)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
            }
            .foregroundStyle(DishTheme.onPrimaryFill)
            .padding(.horizontal, DishSpace.s4)
            .padding(.vertical, DishSpace.s2)
            .background(Capsule().fill(DishTheme.primaryFill))
        }
        .buttonStyle(.capsule)
    }

    private func castBannerView(_ banner: PlayCardCastBannerState) -> some View {
        HStack(spacing: DishSpace.s3) {
            Image(systemName: DishSymbol.moveScreen)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.primary)
            Text(banner.title)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.onSurface)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(banner.remoteTitle) { act(banner.action) }
                .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
        }
        .padding(.horizontal, DishSpace.s4)
        .padding(.vertical, DishSpace.s2)
        .background(
            RoundedRectangle(cornerRadius: DishSize.tileCorner, style: .continuous)
                .fill(DishTheme.surfaceDim)
        )
    }

    @ViewBuilder private var appRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: DishSpace.s3) {
                ForEach(state.tiles) { tile in
                    AppTileView(state: tile, stacked: true, fetchArt: fetchArt, perform: act)
                        .equatable()
                }
            }
        } else {
            HStack(alignment: .top, spacing: DishSpace.s3) {
                ForEach(state.tiles) { tile in
                    AppTileView(state: tile, stacked: false, fetchArt: fetchArt, perform: act)
                        .equatable()
                }
                if state.tiles.count < 3 {
                    ForEach(state.tiles.count ..< 3, id: \.self) { _ in
                        Spacer(minLength: 0)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var actionBar: some View {
        if actionBarCount > 1 {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DishSpace.s4) {
                    actionBarButtons
                }
                VStack(spacing: DishSpace.s4) {
                    actionBarButtons
                }
            }
        } else {
            actionBarButtons
        }
    }

    @ViewBuilder private var actionBarButtons: some View {
        if let primary = state.primaryButton {
            Button { act(primary.action) } label: {
                Label(primary.title, systemImage: primary.symbol)
            }
            .buttonStyle(DishCardActionStyle(emphasis: primary.emphasis))
            .disabled(primary.disabled)
            .accessibilityHint(Text(primary.accessibilityHint))
        }
        if let sound = state.soundButton {
            SoundHereToggleButton(state: sound) { act(sound.action) }
        }
        if let secondary = state.secondaryButton {
            Button { act(secondary.action) } label: {
                Label(secondary.title, systemImage: secondary.symbol)
            }
            .buttonStyle(DishCardActionStyle(emphasis: secondary.emphasis))
            .disabled(secondary.disabled)
            .accessibilityHint(Text(secondary.accessibilityHint))
        }
    }
}

/// D-91 tonal `Sound here` toggle button: gains a 2 pt `DishTheme.primary` edge
/// when active (never colour alone), and a 1 pt `outlineStrong`/`disabled` edge
/// under Increase Contrast when off or disabled.
private struct SoundHereToggleButton: View {
    let state: PlayCardSoundButtonState
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Label(state.title, systemImage: state.symbol)
        }
        .buttonStyle(SoundToggleButtonStyle(isOn: state.isOn))
        .disabled(state.disabled)
        .accessibilityValue(Text(state.accessibilityValue))
        .accessibilityHint(Text(state.accessibilityHint))
        .accessibilityAddTraits(state.isOn ? .isSelected : [])
    }
}

private struct SoundToggleButtonStyle: ButtonStyle {
    let isOn: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let fill = isEnabled ? DishTheme.primaryFill : DishTheme.disabledFill
        let ink = isEnabled ? DishTheme.onPrimaryFill : DishTheme.disabled
        let border: (color: Color, width: CGFloat)? = if isOn, isEnabled {
            (DishTheme.primary, DishSize.soundActiveStroke)
        } else if contrast == .increased {
            (isEnabled ? DishTheme.outlineStrong : DishTheme.disabled, DishSize.contrastStroke)
        } else {
            nil
        }
        configuration.label
            .font(DishFont.headline)
            .foregroundStyle(ink)
            .padding(.horizontal, DishSpace.s8)
            .padding(.vertical, DishSpace.s4)
            .frame(maxWidth: .infinity, minHeight: DishSize.cardActionHeight)
            .background(Capsule().fill(fill))
            .overlay(Capsule().fill(DishTheme.pressWash).opacity(layerOpacity(shown: configuration.isPressed)))
            .overlay {
                if let border {
                    Capsule().strokeBorder(border.color, lineWidth: border.width)
                }
            }
            .scaleEffect(pressedScale(pressed: configuration.isPressed))
            .animation(pressAnimation(pressed: configuration.isPressed), value: configuration.isPressed)
            .hoverEffect(.highlight)
            .contentShape(Capsule())
    }
}

private struct PlayCardZoomSourceModifier: ViewModifier {
    let page: Page
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: page, in: namespace) { config in
                config.clipShape(RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous))
            }
        } else {
            content
        }
    }
}
