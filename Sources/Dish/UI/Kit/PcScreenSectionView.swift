// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// D-91 / D-96 `Screen and sound` grouped section rendered inside `PcDetailPage`.
struct PcScreenSectionView<LivePictureValue: View>: View {
    let state: PcScreenSectionState
    let act: @MainActor (PcScreenAction) -> Void
    @ViewBuilder let livePictureValue: (PcScreenPictureRowState) -> LivePictureValue

    @State private var closingApp: CloseAppConfirmState?
    @State private var forceClosingApp: CloseAppConfirmState?

    var body: some View {
        Section {
            screenStatusRow
            if !state.apps.isEmpty {
                appsGroup
            }
            if !state.showOnOptions.isEmpty {
                showOnGroup
            }
            if state.soundUnsupportedTitle != nil || !state.soundOptions.isEmpty {
                soundGroup
            }
            if let pipeline = state.hostPipelineRow {
                hostPipelineRow(pipeline)
            }
            if let picture = state.pictureRow {
                pictureStatsRow(picture)
            }
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
        .modifier(CloseAppDialog(state: $closingApp) { appId in
            act(.closeApp(appId: appId))
        })
        .modifier(CloseAppDialog(state: $forceClosingApp) { appId in
            act(.forceCloseApp(appId: appId))
        })
    }

    private var screenStatusRow: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            HStack(spacing: DishSpace.s3) {
                Text(state.screenLabel)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.onSurface)
                Spacer()
                Text(state.screenValue)
                    .font(DishFont.subheadline)
                    .foregroundStyle(state.screenValueColor)
            }
            if let liveStatus = state.liveStatus {
                HStack(alignment: .firstTextBaseline, spacing: DishSpace.s3) {
                    StatusMarkView(mark: liveStatus.mark)
                    Text(liveStatus.text)
                        .font(DishFont.detail)
                        .foregroundStyle(liveStatus.textColor)
                    if let suffix = liveStatus.soundOffSuffix {
                        Text(lineSeparator + suffix)
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.muted)
                    }
                }
            }
            if let hint = state.screenHint {
                Text(hint)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
        .padding(.vertical, DishSpace.s1)
    }

    @ViewBuilder private var appsGroup: some View {
        Text(state.appsTitle)
            .font(DishFont.columnTitle)
            .foregroundStyle(DishTheme.muted)
            .listRowBackground(DishTheme.surface)
        ForEach(state.apps) { app in
            PcScreenAppRow(
                state: app,
                play: { act(.playApp(appId: app.id, cardStaysInView: app.cardStaysInView)) },
                askClose: { closingApp = app.closeConfirm },
                askForceClose: { forceClosingApp = app.forceCloseConfirm }
            )
        }
    }

    @ViewBuilder private var showOnGroup: some View {
        Text(state.showOnTitle)
            .font(DishFont.columnTitle)
            .foregroundStyle(DishTheme.muted)
        ForEach(state.showOnOptions) { option in
            selectableOptionRow(
                title: option.title,
                selected: option.selected,
                selectable: option.selectable
            ) {
                if let target = option.target {
                    act(.setVideoTarget(target))
                }
            }
        }
        if let footer = state.targetsFooter {
            HStack(spacing: DishSpace.s3) {
                if state.targetsScanning {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(footer)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
    }

    @ViewBuilder private var soundGroup: some View {
        Text(state.soundTitle)
            .font(DishFont.columnTitle)
            .foregroundStyle(DishTheme.muted)
        if let unsupported = state.soundUnsupportedTitle {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(unsupported)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
                if let hint = state.soundUnsupportedHint {
                    Text(hint)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
        } else {
            ForEach(state.soundOptions) { option in
                selectableOptionRow(
                    title: option.title,
                    selected: option.selected,
                    selectable: option.selectable
                ) {
                    if let action = option.action {
                        act(action)
                    }
                }
            }
        }
    }

    private func hostPipelineRow(_ pipeline: PcScreenHostPipelineRowState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            HStack(alignment: .firstTextBaseline, spacing: DishSpace.s3) {
                Text(pipeline.label)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.onSurface)
                Spacer()
                Text(pipeline.value)
                    .font(DishFont.subheadline)
                    .foregroundStyle(DishTheme.muted)
                    .multilineTextAlignment(.trailing)
            }
            if let note = pipeline.note {
                Text(note)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
        .padding(.vertical, DishSpace.s1)
        .accessibilityElement(children: .combine)
    }

    private func pictureStatsRow(_ picture: PcScreenPictureRowState) -> some View {
        HStack(spacing: DishSpace.s3) {
            Text(picture.label)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.onSurface)
            Spacer()
            livePictureValue(picture)
        }
    }

    @ViewBuilder
    private func selectableOptionRow(
        title: String,
        selected: Bool,
        selectable: Bool,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        if selectable {
            RowButton(action: action) {
                optionRowLabel(title: title, selected: selected, color: DishTheme.onSurface)
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            optionRowLabel(title: title, selected: selected, color: DishTheme.muted)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private func optionRowLabel(title: String, selected: Bool, color: Color) -> some View {
        HStack(spacing: DishSpace.s3) {
            Text(title)
                .font(DishFont.body)
                .foregroundStyle(color)
            Spacer()
            if selected {
                Image(systemName: DishSymbol.check)
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.primary)
            }
        }
    }
}

extension PcScreenSectionView where LivePictureValue == Text {
    init(state: PcScreenSectionState, act: @escaping @MainActor (PcScreenAction) -> Void) {
        self.init(state: state, act: act) { picture in
            Text(picture.value)
                .font(DishFont.numeric)
                .foregroundStyle(DishTheme.muted)
        }
    }
}

private struct PcScreenAppRow: View {
    let state: PcScreenAppRowState
    let play: @MainActor () -> Void
    let askClose: @MainActor () -> Void
    let askForceClose: @MainActor () -> Void

    private var textColor: Color {
        state.selected ? DishTheme.onPrimaryFill : DishTheme.onSurface
    }

    private var glyphColor: Color {
        state.selected ? DishTheme.onPrimaryFill : DishTheme.brandGlyph
    }

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            if state.selected {
                Capsule()
                    .fill(DishTheme.primary)
                    .frame(width: DishSize.appRowBarWidth, height: DishSize.appRowBarHeight)
            }
            AppGlyphView(icon: state.icon, color: glyphColor)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(state.name)
                    .font(DishFont.body)
                    .foregroundStyle(textColor)
                if let status = state.statusText {
                    Text(status)
                        .font(DishFont.detail)
                        .foregroundStyle(state.selected ? DishTheme.onPrimaryFill : DishTheme.success)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let forceClose = state.forceCloseConfirm {
                Button(forceClose.buttonTitle, action: askForceClose)
                    .buttonStyle(DishFixButtonStyle(tint: DishTheme.error))
            } else if let closeConfirm = state.closeConfirm {
                Button(closeConfirm.buttonTitle, action: askClose)
                    .buttonStyle(DishFixButtonStyle(tint: DishTheme.error))
            }
            Button(state.playTitle, action: play)
                .buttonStyle(AppRowPlayButtonStyle(onSelectedRow: state.selected))
                .disabled(!state.playEnabled)
        }
        .padding(.vertical, DishSpace.s1)
        .listRowBackground(state.selected ? DishTheme.primaryFill : DishTheme.surface)
        .accessibilityAddTraits(state.selected ? .isSelected : [])
    }
}

/// Compact pill `Play` button on an app row; switches to `DishTheme.surface`
/// fill when standing on a `primaryFill` selected row (D-91 `detail-screens.md`).
private struct AppRowPlayButtonStyle: ButtonStyle {
    let onSelectedRow: Bool

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill = isEnabled
            ? (onSelectedRow ? DishTheme.surface : DishTheme.primaryFill)
            : DishTheme.disabledFill
        let ink = isEnabled
            ? (onSelectedRow ? DishTheme.onSurface : DishTheme.onPrimaryFill)
            : DishTheme.disabled
        configuration.label
            .font(DishFont.fix)
            .foregroundStyle(ink)
            .padding(.horizontal, DishSpace.s5)
            .frame(minHeight: DishSize.cardActionHeight)
            .background(Capsule().fill(fill))
            .overlay(Capsule().fill(DishTheme.pressWash).opacity(layerOpacity(shown: configuration.isPressed)))
            .scaleEffect(pressedScale(pressed: configuration.isPressed))
            .animation(pressAnimation(pressed: configuration.isPressed), value: configuration.isPressed)
            .hoverEffect(.highlight)
            .contentShape(Capsule())
    }
}
