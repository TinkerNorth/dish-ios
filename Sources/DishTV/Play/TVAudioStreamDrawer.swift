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
        let safeAudio = currentSettings.audio == .mute ? .auto : currentSettings.audio
        _draftAudio = State(initialValue: safeAudio)
        _draftStrategy = State(initialValue: currentSettings.soundStrategy)
    }

    private var hasPendingAudioApply: Bool {
        let baseAudio = currentSettings.audio == .mute ? .auto : currentSettings.audio
        return draftAudio != baseAudio
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            Text(words.audioStreamTitle)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    TVAudioHealthLeaf(pcId: pcId, facts: facts, requestedAudio: draftAudio)
                    actionRows
                    scopeRows
                }
            }
            footerRow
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
            if !hasPendingAudioApply {
                draftAudio = updated.audio == .mute ? .auto : updated.audio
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

    @ViewBuilder private var actionRows: some View {
        if !facts.isMoonlight, facts.audioOn == .otherDevice {
            Button(words.bringSoundHereAction, action: bringSoundHere)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.audioStream.bringHere")
        }
        stepRow(
            id: "tv.audioStream.localMute",
            label: words.audioLocalMuteLabel,
            value: facts.locallyMuted ? words.audioMutedLocallyStatus : words.soundOn,
            valueColor: facts.locallyMuted ? DishTheme.warning : DishTheme.onSurface,
            step: { _ in toggleLocalMute() }
        )
        if !facts.isMoonlight, facts.hostSupportsSound {
            stepRow(
                id: "tv.audioStream.route",
                label: words.whereSoundPlaysSection,
                value: routeLabel(currentRouteChoice),
                step: stepRoute
            )
            if facts.speaksProtocol8 {
                stepRow(
                    id: "tv.audioStream.source",
                    label: words.audioSourceLabel,
                    value: audioSourceLabel(currentAudioSource),
                    step: stepAudioSource
                )
            }
        } else if facts.isMoonlight {
            Text(words.audioMoonlightRoutingNote)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
        }
        stepRow(
            id: "tv.audioStream.format",
            label: words.soundFormatLabel,
            value: soundFormatValueLabel,
            step: stepSoundFormat
        )
        if !facts.isMoonlight {
            stepRow(
                id: "tv.audioStream.capture",
                label: words.soundCaptureLabel,
                value: StreamSettingsFormatting.soundStrategyLabel(draftStrategy, words: words),
                valueColor: facts.strategyLockedByHost ? DishTheme.disabled : DishTheme.onSurface,
                disabled: facts.strategyLockedByHost,
                step: stepSoundStrategy
            )
            if facts.strategyLockedByHost {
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

    @ViewBuilder private var footerRow: some View {
        if hasPendingAudioApply {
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

    private var soundFormatValueLabel: String {
        if draftAudio == .auto, !facts.outputDeviceName.isEmpty {
            return words.audioAutoOutputSummary(
                tvAudioLayoutText(facts.hardwareMaxOutputChannels),
                facts.outputDeviceName
            )
        }
        return StreamSettingsFormatting.audioLabel(draftAudio, words: words)
    }

    private var currentRouteChoice: PlayAudioRouteChoice {
        if let routeV8 = facts.audioRouteV8 {
            switch routeV8 {
            case .withStream, .deviceOnly: return .withScreen
            case .both: return .both
            case .pcOnly: return .pcOnly
            case .off: return .off
            }
        }
        return facts.audioOn == .selfDevice ? .withScreen : .off
    }

    private var currentAudioSource: ScreenAudioSourceV8 {
        facts.audioSourceV8 ?? .systemDefault
    }

    private func routeLabel(_ choice: PlayAudioRouteChoice) -> String {
        switch choice {
        case .withScreen, .bringHere: words.audioRouteThisDeviceOnly
        case .both: words.audioRouteHereAndPc
        case .pcOnly: words.audioRoutePcSpeakersOnly
        case .off: words.off
        }
    }

    private func audioSourceLabel(_ source: ScreenAudioSourceV8) -> String {
        switch source {
        case .systemDefault: words.audioSourceSystem
        case .appProcess: words.audioSourceApp
        case .excludeVoice: words.audioSourceExcludeVoice
        }
    }

    private func bringSoundHere() {
        onSetRoute(.bringHere)
    }

    private func toggleLocalMute() {
        onSetLocalMuted(!facts.locallyMuted)
    }

    private func stepRoute(_ delta: Int) {
        let idx = routeOptions.firstIndex(of: currentRouteChoice) ?? 0
        let count = routeOptions.count
        onSetRoute(routeOptions[((idx + delta) % count + count) % count])
    }

    private func stepAudioSource(_ delta: Int) {
        let all = ScreenAudioSourceV8.allCases
        let idx = all.firstIndex(of: currentAudioSource) ?? 0
        let count = all.count
        onSetAudioSource?(all[((idx + delta) % count + count) % count])
    }

    private func stepSoundFormat(_ delta: Int) {
        let all = StreamAudioPreset.selectableCases
        let idx = all.firstIndex(of: draftAudio) ?? 0
        let count = all.count
        draftAudio = all[((idx + delta) % count + count) % count]
    }

    private func stepSoundStrategy(_ delta: Int) {
        let all = StreamSoundStrategyPreset.allCases
        let idx = all.firstIndex(of: draftStrategy) ?? 0
        let count = all.count
        let next = all[((idx + delta) % count + count) % count]
        draftStrategy = next
        onUpdateSettings { $0.soundStrategy = next }
    }

    private func applyAudioDraft() {
        let next = draftAudio
        onUpdateSettings { $0.audio = next }
    }

    private func discardAudioDraft() {
        draftAudio = currentSettings.audio == .mute ? .auto : currentSettings.audio
    }
}
