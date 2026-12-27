// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishSharedUI
import SwiftUI

/// D-101 6-control Stream Quick Settings sheet (`Resolution`, `Frame rate`,
/// `Bitrate`, `Codec`, `HDR`, `Audio` — all Auto by default) + `Reset to Auto`.
struct StreamQuickSettingsSheet: View {
    let state: StreamQuickSettingsState
    let update: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    let reset: @MainActor () -> Void
    let dismiss: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    resolutionPicker
                    frameRatePicker
                    bitratePicker
                    codecPicker
                    hdrPicker
                    audioPicker
                }
                .listRowBackground(DishTheme.surface)

                Section {
                    Toggle(state.virtualDisplayLabel, isOn: virtualDisplayBinding)
                        .tint(DishTheme.primary)
                }
                .listRowBackground(DishTheme.surface)

                if state.canReset {
                    Section {
                        RowButton(action: reset) {
                            Text(state.resetTitle)
                                .font(DishFont.body)
                                .foregroundStyle(DishTheme.primary)
                        }
                    }
                    .listRowBackground(DishTheme.surface)
                }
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
    }

    private var resolutionPicker: some View {
        Picker(state.resolutionLabel, selection: resolutionBinding) {
            ForEach(state.resolutions) { opt in
                Text(opt.title).tag(opt.value)
            }
        }
        .foregroundStyle(DishTheme.onSurface)
    }

    private var frameRatePicker: some View {
        Picker(state.frameRateLabel, selection: frameRateBinding) {
            ForEach(state.frameRates) { opt in
                Text(opt.title).tag(opt.value)
            }
        }
        .foregroundStyle(DishTheme.onSurface)
    }

    private var bitratePicker: some View {
        Picker(state.bitrateLabel, selection: bitrateBinding) {
            ForEach(state.bitrates) { opt in
                Text(opt.title).tag(opt.value)
            }
        }
        .foregroundStyle(DishTheme.onSurface)
    }

    private var codecPicker: some View {
        Picker(state.codecLabel, selection: codecBinding) {
            ForEach(state.codecs) { opt in
                Text(opt.title).tag(opt.value)
            }
        }
        .foregroundStyle(DishTheme.onSurface)
    }

    private var hdrPicker: some View {
        Picker(state.hdrLabel, selection: hdrBinding) {
            ForEach(state.hdrModes) { opt in
                Text(opt.title).tag(opt.value)
            }
        }
        .foregroundStyle(DishTheme.onSurface)
    }

    private var audioPicker: some View {
        Picker(state.audioLabel, selection: audioBinding) {
            ForEach(state.audioModes) { opt in
                Text(opt.title).tag(opt.value)
            }
        }
        .foregroundStyle(DishTheme.onSurface)
    }

    private var resolutionBinding: Binding<StreamResolutionPreset> {
        Binding(get: { state.current.resolution }, set: { next in update { $0.resolution = next } })
    }

    private var frameRateBinding: Binding<StreamFrameRatePreset> {
        Binding(get: { state.current.frameRate }, set: { next in update { $0.frameRate = next } })
    }

    private var bitrateBinding: Binding<StreamBitratePreset> {
        Binding(get: { state.current.bitrate }, set: { next in update { $0.bitrate = next } })
    }

    private var codecBinding: Binding<StreamCodecPreset> {
        Binding(get: { state.current.codec }, set: { next in update { $0.codec = next } })
    }

    private var hdrBinding: Binding<StreamHdrPreset> {
        Binding(get: { state.current.hdr }, set: { next in update { $0.hdr = next } })
    }

    private var audioBinding: Binding<StreamAudioPreset> {
        Binding(get: { state.current.audio }, set: { next in update { $0.audio = next } })
    }

    private var virtualDisplayBinding: Binding<Bool> {
        Binding(get: { state.current.virtualDisplay }, set: { next in update { $0.virtualDisplay = next } })
    }
}
