// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Trailing `380 pt` (`TVMetrics.drawerWidth`) slide-over `Audio stream` drawer
/// for Apple TV (`D-105`, `D-110`):
/// - Owns ALL live audio controls (local mute, 1-tap reclaim, 4-mode route,
///   staged `Sound format` with Left/Right `.onMoveCommand`, `PC sound capture`,
///   and Audio-only `Save for this game` / `Save for this PC` / `Reset to default`).
package struct TVAudioStreamDrawer: View {
    let pcId: String
    let facts: AudioStreamFacts
    let currentSettings: StreamQuickSettings
    var hasLiveAudioOverrides = false
    var canSaveForGame = false
    let onSetLocalMuted: @MainActor (Bool) -> Void
    let onSetRoute: @MainActor (PlayAudioRouteChoice) -> Void
    var onSetAudioSource: (@MainActor (ScreenAudioSourceV8) -> Void)?
    let onUpdateSettings: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    var onSaveForGame: (@MainActor () -> Void)?
    var onSaveForPc: (@MainActor () -> Void)?
    var onResetAudio: (@MainActor () -> Void)?
    let onDismiss: @MainActor () -> Void

    @State private var draftAudio: StreamAudioPreset
    @State private var draftStrategy: StreamSoundStrategyPreset

    private let words = L10n.app
    private let routeOptions: [PlayAudioRouteChoice] = [.withScreen, .both, .pcOnly, .off]

    package init(
        pcId: String,
        facts: AudioStreamFacts,
        currentSettings: StreamQuickSettings,
        hasLiveAudioOverrides: Bool = false,
        canSaveForGame: Bool = false,
        onSetLocalMuted: @escaping @MainActor (Bool) -> Void,
        onSetRoute: @escaping @MainActor (PlayAudioRouteChoice) -> Void,
        onSetAudioSource: (@MainActor (ScreenAudioSourceV8) -> Void)? = nil,
        onUpdateSettings: @escaping @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void,
        onSaveForGame: (@MainActor () -> Void)? = nil,
        onSaveForPc: (@MainActor () -> Void)? = nil,
        onResetAudio: (@MainActor () -> Void)? = nil,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.pcId = pcId
        self.facts = facts
        self.currentSettings = currentSettings
        self.hasLiveAudioOverrides = hasLiveAudioOverrides
        self.canSaveForGame = canSaveForGame
        self.onSetLocalMuted = onSetLocalMuted
        self.onSetRoute = onSetRoute
        self.onSetAudioSource = onSetAudioSource
        self.onUpdateSettings = onUpdateSettings
        self.onSaveForGame = onSaveForGame
        self.onSaveForPc = onSaveForPc
        self.onResetAudio = onResetAudio
        self.onDismiss = onDismiss
        _draftAudio = State(initialValue: tvAudioNormalizedPreset(currentSettings.audio))
        _draftStrategy = State(initialValue: currentSettings.soundStrategy)
    }

    private var drawerState: TVAudioStreamDrawerState {
        tvAudioStreamDrawerState(
            facts: facts,
            currentSettings: currentSettings,
            draftAudio: draftAudio,
            draftStrategy: draftStrategy,
            words: words
        )
    }

    package var body: some View {
        let state = drawerState
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            Text(words.audioStreamTitle)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    TVAudioHealthLeaf(pcId: pcId, facts: facts, requestedAudio: draftAudio)
                    actionRows(state)
                    scopeRows
                }
            }
            footerRow(hasPendingApply: state.hasPendingApply)
        }
        .padding(DishSpace.s8)
        .frame(width: TVMetrics.drawerWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
        )
        .onChange(of: currentSettings) { _, updated in
            if !drawerState.hasPendingApply {
                draftAudio = tvAudioNormalizedPreset(updated.audio)
            }
            draftStrategy = updated.soundStrategy
        }
        .focusSection()
        #if os(tvOS)
        .onExitCommand(perform: onDismiss)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.audioStreamDrawer")
    }

    @ViewBuilder
    private func actionRows(_ state: TVAudioStreamDrawerState) -> some View {
        if state.showBringHere {
            Button(words.bringSoundHereAction, action: bringSoundHere)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.audioStream.bringHere")
        }
        stepRow(
            id: "tv.audioStream.localMute",
            label: words.audioLocalMuteLabel,
            value: state.localMuteValue,
            valueColor: state.localMuteColor,
            step: { _ in toggleLocalMute() }
        )
        routingRows(state)
        formatAndCaptureRows(state)
    }

    @ViewBuilder
    private func routingRows(_ state: TVAudioStreamDrawerState) -> some View {
        if state.showSatelliteRouting {
            stepRow(
                id: "tv.audioStream.route",
                label: words.whereSoundPlaysSection,
                value: state.routeValue,
                step: { stepRoute($0, current: state.currentRoute) }
            )
            if state.showAudioSource {
                stepRow(
                    id: "tv.audioStream.source",
                    label: words.audioSourceLabel,
                    value: state.audioSourceValue,
                    step: { stepAudioSource($0, current: state.currentSource) }
                )
            }
        } else if state.showMoonlightNote {
            Text(words.audioMoonlightRoutingNote)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
        }
    }

    @ViewBuilder
    private func formatAndCaptureRows(_ state: TVAudioStreamDrawerState) -> some View {
        stepRow(
            id: "tv.audioStream.format",
            label: words.soundFormatLabel,
            value: state.soundFormatValue,
            step: stepSoundFormat
        )
        if state.showCaptureRow {
            stepRow(
                id: "tv.audioStream.capture",
                label: words.soundCaptureLabel,
                value: state.captureValue,
                valueColor: state.captureColor,
                disabled: state.captureLocked,
                step: stepSoundStrategy
            )
            if state.captureLocked {
                Text(words.soundStrategyLockedNote)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
            }
        }
    }

    @ViewBuilder private var scopeRows: some View {
        if hasLiveAudioOverrides {
            if canSaveForGame, let onSaveForGame {
                Button(words.saveAudioForThisGame, action: onSaveForGame)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                    .accessibilityIdentifier("tv.audioStream.saveForGame")
            }
            if let onSaveForPc {
                Button(words.saveAudioForThisPc, action: onSaveForPc)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                    .accessibilityIdentifier("tv.audioStream.saveForPc")
            }
            if let onResetAudio {
                Button(words.resetAudioToDefault, action: onResetAudio)
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                    .accessibilityIdentifier("tv.audioStream.reset")
            }
        }
    }

    @ViewBuilder
    private func footerRow(hasPendingApply: Bool) -> some View {
        if hasPendingApply {
            HStack(spacing: DishSpace.s4) {
                Button(words.applyChangesAction, action: applyAudioDraft)
                    .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                    .accessibilityIdentifier("tv.audioStream.apply")
                Button(words.discardChangesAction, action: discardAudioDraft)
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                    .accessibilityIdentifier("tv.audioStream.discard")
            }
        } else {
            Button(words.done, action: onDismiss)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.audioStream.done")
        }
    }

    private func stepRow(
        id: String,
        label: String,
        value: String,
        valueColor: Color = DishTheme.onSurface,
        disabled: Bool = false,
        step: @escaping @MainActor (Int) -> Void
    ) -> some View {
        Button { step(1) } label: {
            HStack(spacing: DishSpace.s4) {
                Text(label)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                Spacer(minLength: DishSpace.s2)
                Text(value)
                    .font(DishFont.subheadline.weight(.semibold))
                    .foregroundStyle(valueColor)
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .disabled(disabled)
        #if os(tvOS)
        .onMoveCommand { direction in
            if direction == .left {
                step(-1)
            } else if direction == .right {
                step(1)
            }
        }
        #endif
        .accessibilityIdentifier(id)
    }

    private func bringSoundHere() {
        onSetRoute(.bringHere)
    }

    private func toggleLocalMute() {
        onSetLocalMuted(!facts.locallyMuted)
    }

    private func stepRoute(_ delta: Int, current: PlayAudioRouteChoice) {
        onSetRoute(tvShiftedOption(current, by: delta, in: routeOptions))
    }

    private func stepAudioSource(_ delta: Int, current: ScreenAudioSourceV8) {
        onSetAudioSource?(tvShiftedOption(current, by: delta, in: ScreenAudioSourceV8.allCases))
    }

    private func stepSoundFormat(_ delta: Int) {
        draftAudio = tvShiftedOption(draftAudio, by: delta, in: StreamAudioPreset.selectableCases)
    }

    private func stepSoundStrategy(_ delta: Int) {
        let next = tvShiftedOption(draftStrategy, by: delta, in: StreamSoundStrategyPreset.allCases)
        draftStrategy = next
        onUpdateSettings { $0.soundStrategy = next }
    }

    private func applyAudioDraft() {
        let next = draftAudio
        onUpdateSettings { $0.audio = next }
    }

    private func discardAudioDraft() {
        draftAudio = tvAudioNormalizedPreset(currentSettings.audio)
    }
}
