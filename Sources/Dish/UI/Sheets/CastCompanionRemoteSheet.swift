// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Companion remote sheet when casting a PC's picture to a Chromecast TV (`D-107`):
/// TV speakers vs private listening, Chromecast telemetry HUD (`POST /api/screen/overlay`),
/// Pull to this device, On-Screen Pad, Open Mouse, Show Desktop, and Stop TV stream.
struct CastCompanionRemoteSheet: View {
    let pcId: String

    @Environment(PlaySessionStore.self) private var playStore
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        let state = castCompanionRemoteState(pcs: playStore.homePlayCardsFacts.pcs, pcId: pcId)
        CastCompanionRemoteSheetBody(
            state: state,
            setPrivateListening: { setPrivateListening($0) },
            setOverlayMode: { playStore.performScreen(.setCastOverlayMode($0), on: pcId) },
            pullHere: pullHere,
            openPad: openPad,
            openMouse: openMouse,
            showDesktop: { playStore.pressPlayAppTile(appId: ScreenDecisions.desktopAppId, on: pcId, cardStaysInView: true) },
            stopTv: stopTv,
            dismiss: { navigation.send(.closeSheet) }
        )
    }

    private func setPrivateListening(_ privateOn: Bool) {
        if privateOn {
            playStore.performScreen(.setSoundHere(true), on: pcId)
        } else {
            playStore.performScreen(.setSoundWithPicture, on: pcId)
        }
    }

    private func pullHere() {
        navigation.send(.closeSheet)
        playStore.showScreenHere(on: pcId)
    }

    private func openPad() {
        navigation.send(.closeSheet)
        navigation.send(.openPlay(.gamepad))
    }

    private func openMouse() {
        navigation.send(.closeSheet)
        playStore.openMouse(for: pcId)
        navigation.send(.openPlay(.mouse))
    }

    private func stopTv() {
        navigation.send(.closeSheet)
        playStore.performScreen(.stopStreaming, on: pcId)
    }
}

struct CastCompanionRemoteSheetBody: View {
    let state: CastCompanionRemoteState
    let setPrivateListening: @MainActor (Bool) -> Void
    let setOverlayMode: @MainActor (CastOverlayMode) -> Void
    let pullHere: @MainActor () -> Void
    let openPad: @MainActor () -> Void
    let openMouse: @MainActor () -> Void
    let showDesktop: @MainActor () -> Void
    let stopTv: @MainActor () -> Void
    let dismiss: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(state.statusLine)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.onSurface)
                }
                .listRowBackground(DishTheme.surface)

                if state.soundSupported {
                    Section {
                        LabeledContent(state.audioStreamLabel, value: state.audioStreamSummary)
                            .foregroundStyle(DishTheme.onSurface)
                        Picker(state.soundSectionTitle, selection: soundBinding) {
                            ForEach(state.soundChoices) { choice in
                                Text(choice.title).tag(choice.value)
                            }
                        }
                        .pickerStyle(.segmented)
                    } header: {
                        SectionEyebrow(title: state.soundSectionTitle, color: DishTheme.muted)
                    }
                    .listRowBackground(DishTheme.surface)
                }

                Section {
                    Picker(state.overlayLabel, selection: overlayBinding) {
                        ForEach(state.overlayOptions) { option in
                            Text(option.title).tag(option.value)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    SectionEyebrow(title: state.overlayLabel, color: DishTheme.muted)
                }
                .listRowBackground(DishTheme.surface)

                Section {
                    RowButton(action: pullHere) {
                        Label(state.pullHereTitle, systemImage: DishSymbol.picture)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.primary)
                    }
                    RowButton(action: openPad) {
                        Label(state.openPadTitle, systemImage: DishSymbol.controls)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.onSurface)
                    }
                    RowButton(action: openMouse) {
                        Label(state.openMouseTitle, systemImage: DishSymbol.mouse)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.onSurface)
                    }
                    RowButton(action: showDesktop) {
                        Label(state.showDesktopTitle, systemImage: DishSymbol.pc)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.onSurface)
                    }
                    RowButton(action: stopTv) {
                        Label(state.stopTvTitle, systemImage: DishSymbol.stop)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.error)
                    }
                }
                .listRowBackground(DishTheme.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DishTheme.background)
            .navigationTitle(state.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(state.doneTitle, action: dismiss)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var soundBinding: Binding<Bool> {
        Binding(get: { state.isPrivateListening }, set: { setPrivateListening($0) })
    }

    private var overlayBinding: Binding<CastOverlayMode> {
        Binding(get: { state.overlayMode }, set: { setOverlayMode($0) })
    }
}
