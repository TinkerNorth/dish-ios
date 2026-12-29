// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Rich D-105 / D-110 live `Audio stream` sheet opened from `PictureCommandOverlay`.
/// Owns ALL live audio controls (`Mute on this device`, `AVRoutePickerView`,
/// 4-mode `Where sound plays`, `Sound format`, `PC sound capture`, and Audio-only
/// Save/Reset), isolating 2 Hz live health metrics inside `PlayAudioHealthObserver`.
struct PlayAudioStreamSheet: View {
    let pcId: String
    let facts: AudioStreamFacts
    let state: PlayAudioStreamSheetState
    let onSetLocalMuted: @MainActor (Bool) -> Void
    let onSetRoute: @MainActor (PlayAudioRouteChoice) -> Void
    var onSetAudioSource: @MainActor (ScreenAudioSourceV8) -> Void = { _ in }
    let onUpdateSettings: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    let onSaveForGame: @MainActor () -> Void
    let onSaveForPc: @MainActor () -> Void
    let onReset: @MainActor () -> Void
    let onDismiss: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            List {
                liveHealthSection
                if let mismatch = state.capturedMismatchBanner {
                    mismatchSection(mismatch)
                }
                localMuteAndOutputSection
                streamRouteSection
                formatAndCaptureSection
                if state.canSaveSession {
                    scopeSection
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DishTheme.background)
            .navigationTitle(state.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(state.doneTitle, action: onDismiss)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }

    private var liveHealthSection: some View {
        Section {
            PlayAudioHealthObserver(pcId: pcId, facts: facts)
        } header: {
            SectionEyebrow(title: state.healthSectionTitle, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }

    private func mismatchSection(_ message: String) -> some View {
        Section {
            ErrorBanner(tone: .warning, title: message, detail: nil)
                .listRowInsets(EdgeInsets())
        }
        .listRowBackground(EmptyView())
    }

    private var localMuteAndOutputSection: some View {
        Section {
            Toggle(state.localMuteLabel, isOn: localMuteBinding)
                .foregroundStyle(DishTheme.onSurface)
                .accessibilityIdentifier("play.audio.localMute")
            #if !os(tvOS)
            HStack {
                Text(state.outputSectionTitle)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.onSurface)
                Spacer(minLength: DishSpace.s4)
                AudioRoutePickerView()
                    .frame(width: DishSize.cardActionHeight, height: DishSize.cardActionHeight)
            }
            #endif
        } footer: {
            SettingsFooter(text: state.localMuteHint)
        }
        .listRowBackground(DishTheme.surface)
    }

    @ViewBuilder
    private var streamRouteSection: some View {
        if state.isSatellite {
            Section {
                if state.audioOnOtherDevice {
                    RowButton(action: bringSoundHere) {
                        Label(state.bringSoundHereTitle, systemImage: DishSymbol.soundActive)
                            .font(DishFont.headline)
                            .foregroundStyle(DishTheme.primary)
                    }
                    .accessibilityIdentifier("play.audio.bringHere")
                }
                Picker(state.routeSectionTitle, selection: routeBinding) {
                    ForEach(state.routeOptions) { option in
                        Text(option.title).tag(option.value)
                    }
                }
                .foregroundStyle(DishTheme.onSurface)
                .disabled(!state.hostSupportsSound)
                if state.showsAudioSource {
                    Picker(state.audioSourceLabel, selection: audioSourceBinding) {
                        ForEach(state.audioSourceOptions) { option in
                            Text(option.title).tag(option.value)
                        }
                    }
                    .foregroundStyle(DishTheme.onSurface)
                    .accessibilityIdentifier("play.audio.source")
                }
            } header: {
                SectionEyebrow(title: state.routeSectionTitle, color: DishTheme.muted)
            }
            .listRowBackground(DishTheme.surface)
        } else if let note = state.moonlightRoutingNote {
            Section {
                Text(note)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            } header: {
                SectionEyebrow(title: state.routeSectionTitle, color: DishTheme.muted)
            }
            .listRowBackground(DishTheme.surface)
        }
    }

    private var formatAndCaptureSection: some View {
        Section {
            Picker(state.soundFormatLabel, selection: soundFormatBinding) {
                ForEach(state.soundFormatOptions) { option in
                    Text(option.title).tag(option.value)
                }
            }
            .foregroundStyle(DishTheme.onSurface)
            if state.isSatellite {
                Picker(state.soundCaptureLabel, selection: soundCaptureBinding) {
                    ForEach(state.soundCaptureOptions) { option in
                        Text(option.title).tag(option.value)
                    }
                }
                .foregroundStyle(DishTheme.onSurface)
                .disabled(state.soundCaptureLocked)
            }
        } footer: {
            if let locked = state.soundCaptureLockedNote {
                SettingsFooter(text: locked)
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private var scopeSection: some View {
        Section {
            if let title = state.saveForGameTitle {
                RowButton(action: onSaveForGame) {
                    Text(title).font(DishFont.body).foregroundStyle(DishTheme.primary)
                }
            }
            if let title = state.saveForPcTitle {
                RowButton(action: onSaveForPc) {
                    Text(title).font(DishFont.body).foregroundStyle(DishTheme.primary)
                }
            }
            if let resetTitle = state.resetTitle {
                RowButton(action: onReset) {
                    Text(resetTitle).font(DishFont.body).foregroundStyle(DishTheme.primary)
                }
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private var localMuteBinding: Binding<Bool> {
        Binding(get: { state.locallyMuted }, set: { onSetLocalMuted($0) })
    }

    private var routeBinding: Binding<PlayAudioRouteChoice> {
        Binding(
            get: { state.selectedRoute == .bringHere ? .withScreen : state.selectedRoute },
            set: { onSetRoute($0) }
        )
    }

    private var audioSourceBinding: Binding<ScreenAudioSourceV8> {
        Binding(
            get: { state.selectedAudioSource },
            set: { onSetAudioSource($0) }
        )
    }

    private var soundFormatBinding: Binding<StreamAudioPreset> {
        Binding(
            get: { state.currentSettings.audio == .mute ? .auto : state.currentSettings.audio },
            set: { next in onUpdateSettings { $0.audio = next } }
        )
    }

    private var soundCaptureBinding: Binding<StreamSoundStrategyPreset> {
        Binding(
            get: { state.currentSettings.soundStrategy },
            set: { next in onUpdateSettings { $0.soundStrategy = next } }
        )
    }

    private func bringSoundHere() {
        onSetRoute(.bringHere)
    }
}

/// Isolated 2 Hz leaf view reading `audioStreamHealth` and `livePictureTelemetry`
/// without causing parent controls in `PlayAudioStreamSheet` to re-evaluate.
private struct PlayAudioHealthObserver: View {
    let pcId: String
    let facts: AudioStreamFacts

    @Environment(PlaySessionStore.self) private var playStore

    var body: some View {
        let rows = playAudioStreamLiveRows(facts: facts, health: playStore.audioStreamHealth(for: pcId))
        ForEach(rows) { row in
            HStack(spacing: DishSpace.s4) {
                Text(row.label)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                Spacer(minLength: DishSpace.s4)
                Text(row.value)
                    .font(DishFont.monoDetail)
                    .monospacedDigit()
                    .foregroundStyle(row.valueColor)
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}
