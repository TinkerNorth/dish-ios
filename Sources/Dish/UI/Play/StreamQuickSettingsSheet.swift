// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishSharedUI
import SwiftUI

/// D-103 10-knob Stream Settings sheet supporting Global, Per-PC, Per-Game,
/// and live mid-stream `This session` editing with optional promotion actions
/// (`Save for this game` / `Save for this PC`) and `Reset to default`.
struct StreamQuickSettingsSheet: View {
    let state: StreamQuickSettingsState
    let update: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    let reset: @MainActor () -> Void
    let dismiss: @MainActor () -> Void
    var saveForGame: (@MainActor () -> Void)?
    var saveForPc: (@MainActor () -> Void)?

    var body: some View {
        NavigationStack {
            List {
                StreamSettingsKnobSections(state: state, update: update)
                if state.canSaveSession {
                    saveSessionSection
                }
                if state.canReset {
                    resetSection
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
        .preferredColorScheme(state.isLiveSession ? .dark : nil)
    }

    private var saveSessionSection: some View {
        Section {
            if let title = state.saveForGameTitle, let saveForGame {
                RowButton(action: saveForGame) {
                    Text(title)
                        .font(DishFont.body)
                        .foregroundStyle(DishTheme.primary)
                }
            }
            if let title = state.saveForPcTitle, let saveForPc {
                RowButton(action: saveForPc) {
                    Text(title)
                        .font(DishFont.body)
                        .foregroundStyle(DishTheme.primary)
                }
            }
        } footer: {
            if let footer = state.scopeFooter {
                SettingsFooter(text: footer)
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private var resetSection: some View {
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

/// Reusable 10-knob grouped sections shared by `StreamQuickSettingsSheet`,
/// `GameDetailSheet`, and `SettingsPage` (`D-103`).
struct StreamSettingsKnobSections: View {
    let state: StreamQuickSettingsState
    let update: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void

    @State private var bitrateGuideExpanded = false

    var body: some View {
        videoAndBitrateSection
        codecAndDisplaySection
        if !state.isLiveSession {
            audioSection
        }
    }

    private var videoAndBitrateSection: some View {
        Section {
            knobPicker(
                title: state.resolutionLabel,
                knob: .resolution,
                selection: resolutionBinding,
                options: state.resolutions
            )
            knobPicker(
                title: state.frameRateLabel,
                knob: .frameRate,
                selection: frameRateBinding,
                options: state.frameRates
            )
            knobPicker(
                title: state.hdrLabel,
                knob: .hdr,
                selection: hdrBinding,
                options: state.hdrModes
            )
            bitratePickerBlock
            knobPicker(
                title: state.pacingLabel,
                knob: .pacingMode,
                selection: pacingBinding,
                options: state.pacingModes
            )
        } header: {
            if !state.isLiveSession {
                SectionEyebrow(title: state.videoSectionTitle, color: DishTheme.muted)
            }
        } footer: {
            SettingsFooter(text: state.autoSummary)
        }
        .listRowBackground(DishTheme.surface)
    }

    private var bitratePickerBlock: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            knobPicker(
                title: state.bitrateLabel,
                knob: .bitrate,
                selection: bitrateBinding,
                options: state.bitrates
            )
            if let savedLegacy = state.savedLegacyBitrateLabel {
                Text(savedLegacy)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.primary)
            }
            Text(state.bitrateExplanation)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
            DisclosureGroup(state.bitrateGuideTitle, isExpanded: $bitrateGuideExpanded) {
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    ForEach(state.bitrateGuideRows) { row in
                        HStack(alignment: .top, spacing: DishSpace.s3) {
                            Text(row.label)
                                .font(DishFont.monoDetail)
                                .monospacedDigit()
                                .foregroundStyle(DishTheme.onSurface)
                                .frame(minWidth: DishSize.cardBatteryColumn, alignment: .leading)
                            Text(row.detail)
                                .font(DishFont.caption)
                                .foregroundStyle(DishTheme.muted)
                        }
                    }
                }
                .padding(.top, DishSpace.s2)
            }
            .font(DishFont.detail)
            .foregroundStyle(DishTheme.primary)
        }
    }

    private var codecAndDisplaySection: some View {
        Section {
            knobPicker(
                title: state.codecLabel,
                knob: .codec,
                selection: codecBinding,
                options: state.codecs
            )
            knobPicker(
                title: state.colorLabel,
                knob: .color,
                selection: colorBinding,
                options: state.colorModes
            )
            knobPicker(
                title: state.displayStrategyLabel,
                knob: .displayStrategy,
                selection: displayStrategyBinding,
                options: state.displayStrategies
            )
            if state.isSatellite {
                knobPicker(
                    title: state.sessionModeLabel,
                    knob: .sessionMode,
                    selection: sessionModeBinding,
                    options: state.sessionModes
                )
            }
        }
        .listRowBackground(DishTheme.surface)
    }

    private var audioSection: some View {
        Section {
            knobPicker(
                title: state.audioLabel,
                knob: .audio,
                selection: audioBinding,
                options: state.audioModes
            )
            if state.isSatellite {
                soundStrategyPickerBlock
            }
        } header: {
            SectionEyebrow(title: state.audioSectionTitle, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }

    private var soundStrategyPickerBlock: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            knobPicker(
                title: state.soundStrategyLabel,
                knob: .soundStrategy,
                selection: soundStrategyBinding,
                options: state.soundStrategies
            )
            .disabled(state.soundStrategyLocked)
            if let lockedNote = state.soundStrategyLockedNote {
                Text(lockedNote)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
            }
        }
    }

    private func knobPicker<Value: Hashable>(
        title: String,
        knob: StreamSettingKnob,
        selection: Binding<Value>,
        options: [QuickSettingOption<Value>]
    ) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Picker(title, selection: selection) {
                ForEach(options) { opt in
                    Text(opt.title).tag(opt.value)
                }
            }
            .foregroundStyle(DishTheme.onSurface)
            if let badge = state.badge(for: knob) {
                Text(badge.text)
                    .font(DishFont.detail)
                    .foregroundStyle(badge.tint)
            }
        }
    }

    private var resolutionBinding: Binding<StreamResolutionPreset> {
        Binding(get: { state.current.resolution }, set: { next in update { $0.resolution = next } })
    }

    private var frameRateBinding: Binding<StreamFrameRatePreset> {
        Binding(
            get: {
                state.frameRates.contains(where: { $0.value == state.current.frameRate })
                    ? state.current.frameRate
                    : .auto
            },
            set: { next in update { $0.frameRate = next } }
        )
    }

    private var hdrBinding: Binding<StreamHdrPreset> {
        Binding(
            get: {
                state.hdrModes.contains(where: { $0.value == state.current.hdr })
                    ? state.current.hdr
                    : .auto
            },
            set: { next in update { $0.hdr = next } }
        )
    }

    private var bitrateBinding: Binding<StreamBitratePreset> {
        Binding(
            get: { state.current.bitrate },
            set: { next in
                update {
                    $0.bitrate = next
                    $0.bitrateMbps = next.mbps
                }
            }
        )
    }

    private var pacingBinding: Binding<StreamPacingMode> {
        Binding(get: { state.current.pacingMode }, set: { next in update { $0.pacingMode = next } })
    }

    private var codecBinding: Binding<StreamCodecPreset> {
        Binding(
            get: {
                state.codecs.contains(where: { $0.value == state.current.codec })
                    ? state.current.codec
                    : .auto
            },
            set: { next in update { $0.codec = next } }
        )
    }

    private var colorBinding: Binding<StreamColorPreset> {
        Binding(
            get: {
                state.colorModes.contains(where: { $0.value == state.current.color })
                    ? state.current.color
                    : .yuv420
            },
            set: { next in update { $0.color = next } }
        )
    }

    private var audioBinding: Binding<StreamAudioPreset> {
        Binding(get: { state.current.audio }, set: { next in update { $0.audio = next } })
    }

    private var soundStrategyBinding: Binding<StreamSoundStrategyPreset> {
        Binding(get: { state.current.soundStrategy }, set: { next in update { $0.soundStrategy = next } })
    }

    private var displayStrategyBinding: Binding<StreamDisplayStrategyPreset> {
        Binding(get: { state.current.displayStrategy }, set: { next in update { $0.displayStrategy = next } })
    }

    private var sessionModeBinding: Binding<StreamSessionModePreset> {
        Binding(get: { state.current.sessionMode }, set: { next in update { $0.sessionMode = next } })
    }
}
