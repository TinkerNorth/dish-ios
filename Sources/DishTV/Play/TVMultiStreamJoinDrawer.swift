// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// 10-foot Apple TV Protocol 8 Multi-Stream Join choice modal/drawer (`MS-TVOS-01`, `D-112`):
/// initial focus lands on `Join stream`, followed by unused physical monitors,
/// `Start new screen` (with honest disabled reason when unavailable + Windows
/// shared-focus note), and Admin-only confirmed `Take over`.
package struct TVMultiStreamJoinDrawer: View {
    private enum JoinFocus: Hashable {
        case fallbackJoin
        case join
        case physical(String)
        case startNew
        case takeOver
        case cancel
    }

    let pcId: String
    let appId: String?
    let onDismiss: @MainActor () -> Void

    @Environment(PlaySessionStore.self) private var playStore
    @FocusState private var focused: JoinFocus?
    @State private var confirmTakeOver = false

    private let words = L10n.app

    package init(
        pcId: String,
        appId: String?,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.pcId = pcId
        self.appId = appId
        self.onDismiss = onDismiss
    }

    package var body: some View {
        let state = tvMultiStreamJoinState(
            pcName: tvMultiStreamPcName(pcs: playStore.homePlayCardsFacts.pcs, pcId: pcId),
            facts: playStore.multiStreamFacts(for: pcId),
            words: words
        )
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                header(state)
                if let conflictMessage = state.conflictMessage {
                    conflictBanner(message: conflictMessage, fallbackDisplayId: state.conflictFallbackDisplayId, state: state)
                }
                joinButton(state)
                unusedPhysicalSection(state)
                startNewSection(state)
                if let takeOverTitle = state.takeOverTitle,
                   let takeOverSubtitle = state.takeOverSubtitle
                {
                    takeOverSection(title: takeOverTitle, subtitle: takeOverSubtitle)
                }
            }
            .tvOverscanSafeArea()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DishTheme.background.ignoresSafeArea())
        .onAppear(perform: appear)
        .onDisappear(perform: clearConflict)
        .confirmationDialog(
            state.confirmTakeOverTitle,
            isPresented: $confirmTakeOver,
            titleVisibility: .visible
        ) {
            Button(tvMultiStreamTakeOverActionTitle(state.takeOverTitle, words: words), role: .destructive) {
                choose(.takeOver)
            }
            Button(state.cancelTitle, role: .cancel) {}
        } message: {
            Text(state.confirmTakeOverMessage)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.multiStreamJoin")
    }

    private func header(_ state: TVMultiStreamJoinState) -> some View {
        HStack {
            Text(state.title)
                .font(DishFont.title)
                .foregroundStyle(DishTheme.onSurface)
            Spacer(minLength: 0)
            Button(state.cancelTitle, action: dismissDrawer)
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                .focused($focused, equals: .cancel)
                .accessibilityIdentifier("tv.multiStreamJoin.cancel")
        }
        .focusSection()
    }

    private func conflictBanner(
        message: String,
        fallbackDisplayId: String?,
        state: TVMultiStreamJoinState
    ) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            Text(message)
                .font(DishFont.subheadline)
                .foregroundStyle(DishTheme.warning)
                .accessibilityIdentifier("tv.multiStreamJoin.conflictMessage")
            if let fallbackDisplayId {
                Button(state.joinLiveScreenTitle) {
                    choose(.watchTogether(displayId: fallbackDisplayId))
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .focused($focused, equals: .fallbackJoin)
                .accessibilityIdentifier("tv.multiStreamJoin.fallbackJoin")
            }
        }
        .padding(DishSpace.s6)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.warningFill)
        )
        .focusSection()
    }

    private func joinButton(_ state: TVMultiStreamJoinState) -> some View {
        Button { choose(.watchTogether(displayId: state.joinDisplayId)) } label: {
            choiceRowContent(
                title: state.joinTitle,
                subtitle: state.joinSubtitle,
                symbol: DishSymbol.viewers,
                tint: DishTheme.primary,
                enabled: true
            )
        }
        .buttonStyle(TVRowButtonStyle())
        .focused($focused, equals: .join)
        .accessibilityIdentifier("tv.multiStreamJoin.join")
    }

    @ViewBuilder
    private func unusedPhysicalSection(_ state: TVMultiStreamJoinState) -> some View {
        if !state.unusedPhysicalDisplays.isEmpty {
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                ForEach(state.unusedPhysicalDisplays) { display in
                    Button { choose(.unusedPhysicalDisplay(displayId: display.id)) } label: {
                        choiceRowContent(
                            title: display.title,
                            subtitle: display.subtitle,
                            symbol: DishSymbol.picture,
                            tint: DishTheme.primary,
                            enabled: true
                        )
                    }
                    .buttonStyle(TVRowButtonStyle())
                    .focused($focused, equals: .physical(display.id))
                    .accessibilityIdentifier("tv.multiStreamJoin.physical.\(display.id)")
                }
            }
            .focusSection()
        }
    }

    private func startNewSection(_ state: TVMultiStreamJoinState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Button { choose(.ownVirtualScreen) } label: {
                choiceRowContent(
                    title: state.startNewTitle,
                    subtitle: state.startNewSubtitle,
                    symbol: DishSymbol.picture,
                    tint: tvMultiStreamEnabledTint(state.startNewEnabled),
                    enabled: state.startNewEnabled
                )
            }
            .buttonStyle(TVRowButtonStyle())
            .disabled(!state.startNewEnabled)
            .focused($focused, equals: .startNew)
            .accessibilityIdentifier("tv.multiStreamJoin.startNew")

            if let note = state.startNewDisabledNote {
                Text(note)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.warning)
                    .accessibilityIdentifier("tv.multiStreamJoin.disabledNote")
            }
            Text(state.sharedFocusNote)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
        }
        .focusSection()
    }

    private func takeOverSection(title: String, subtitle: String) -> some View {
        Button { confirmTakeOver = true } label: {
            choiceRowContent(
                title: title,
                subtitle: subtitle,
                symbol: DishSymbol.moveScreen,
                tint: DishTheme.error,
                enabled: true
            )
        }
        .buttonStyle(TVRowButtonStyle())
        .focused($focused, equals: .takeOver)
        .accessibilityIdentifier("tv.multiStreamJoin.takeOver")
    }

    private func choiceRowContent(
        title: String,
        subtitle: String,
        symbol: String,
        tint: Color,
        enabled: Bool
    ) -> some View {
        HStack(spacing: DishSpace.s6) {
            Image(systemName: symbol)
                .font(DishFont.headline)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(title)
                    .font(DishFont.headline)
                    .foregroundStyle(tvMultiStreamEnabledTextColor(enabled))
                Text(subtitle)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
            Spacer(minLength: 0)
        }
    }

    private func appear() {
        let hasFallback = playStore.multiStreamFacts(for: pcId).joinConflict?.fallbackAttachDisplayId != nil
        focused = hasFallback ? .fallbackJoin : .join
        playStore.performMultiStream(.refreshHostDisplays, on: pcId)
        playStore.performMultiStream(.refreshStreamsRoster, on: pcId)
    }

    private func dismissDrawer() {
        playStore.performMultiStream(.clearMultiStreamConflict, on: pcId)
        onDismiss()
    }

    private func clearConflict() {
        playStore.performMultiStream(.clearMultiStreamConflict, on: pcId)
    }

    private func choose(_ mode: MultiStreamJoinMode) {
        onDismiss()
        playStore.performMultiStream(.joinMultiStream(mode: mode, appId: appId), on: pcId)
    }
}
