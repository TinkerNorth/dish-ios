// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Trailing `380 pt` (`TVMetrics.drawerWidth`) slide-over Video Stream Quick
/// Settings drawer over live video (`D-97`, `D-103`, `D-110`, `NAV-TVOS-8`):
/// - Strictly Video knobs ONLY (zero audio controls; hides Session mode on Moonlight)
/// - Staged `draft` with 350 ms Fast Path 1 debounce owned by `StreamSettingsCoordinator`
/// - Explicit `Apply changes` / `Discard` guard for Fast Path 2/3 & Moonlight
/// - Bidirectional `.onMoveCommand` (`left` / `right`) stepping on every knob.
package struct TVQuickSettingsDrawer: View {
    let current: StreamQuickSettings
    var display = ScreenDisplayMetrics()
    var capabilities: StreamCapabilityGate?
    var isMoonlight = false
    var hasLiveOverrides = false
    var canSaveForGame = false
    let onUpdate: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    var onUpdateDebounced: (@MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void)?
    var onFlushDebounced: (@MainActor () -> Void)?
    var onCancelDebounced: (@MainActor () -> Void)?
    let onReset: @MainActor () -> Void
    var onSaveForGame: (@MainActor () -> Void)?
    var onSaveForPc: (@MainActor () -> Void)?
    var onRequestDiscardConfirm: (@MainActor (@escaping @MainActor () -> Void, @escaping @MainActor () -> Void) -> Void)?
    let onDismiss: @MainActor () -> Void

    @State private var draft: StreamQuickSettings
    @State private var pendingFastPath1Flush = false
    @State private var showBitrateGuide = false

    private let words = L10n.app

    package init(
        current: StreamQuickSettings,
        display: ScreenDisplayMetrics = ScreenDisplayMetrics(),
        capabilities: StreamCapabilityGate? = nil,
        isMoonlight: Bool = false,
        hasLiveOverrides: Bool = false,
        canSaveForGame: Bool = false,
        onUpdate: @escaping @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void,
        onUpdateDebounced: (@MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void)? = nil,
        onFlushDebounced: (@MainActor () -> Void)? = nil,
        onCancelDebounced: (@MainActor () -> Void)? = nil,
        onReset: @escaping @MainActor () -> Void,
        onSaveForGame: (@MainActor () -> Void)? = nil,
        onSaveForPc: (@MainActor () -> Void)? = nil,
        onRequestDiscardConfirm: (@MainActor (@escaping @MainActor () -> Void, @escaping @MainActor () -> Void) -> Void)? = nil,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.current = current
        self.display = display
        self.capabilities = capabilities
        self.isMoonlight = isMoonlight
        self.hasLiveOverrides = hasLiveOverrides
        self.canSaveForGame = canSaveForGame
        self.onUpdate = onUpdate
        self.onUpdateDebounced = onUpdateDebounced
        self.onFlushDebounced = onFlushDebounced
        self.onCancelDebounced = onCancelDebounced
        self.onReset = onReset
        self.onSaveForGame = onSaveForGame
        self.onSaveForPc = onSaveForPc
        self.onRequestDiscardConfirm = onRequestDiscardConfirm
        self.onDismiss = onDismiss
        _draft = State(initialValue: current)
    }

    private var gate: StreamCapabilityGate {
        tvQuickSettingsCapabilityGate(capabilities: capabilities, display: display)
    }

    private var drawerState: TVQuickSettingsDrawerState {
        tvQuickSettingsDrawerState(
            current: current,
            draft: draft,
            display: display,
            isMoonlight: isMoonlight,
            words: words
        )
    }

    package var body: some View {
        let state = drawerState
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            header(autoSummary: state.autoSummary)
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    knobRows(state)
                    bitrateExplanationBlock(state)
                    sessionActions(state)
                }
            }
            footerActions(hasPendingApply: state.hasPendingApply)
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
        .onChange(of: current) { _, updated in
            if !drawerState.hasPendingApply, !pendingFastPath1Flush {
                draft = updated
            }
        }
        .onDisappear(perform: flushFastPath1OnDismiss)
        .focusSection()
        #if os(tvOS)
        .onExitCommand(perform: requestDismiss)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.quickSettingsDrawer")
    }

    private func header(autoSummary: String) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(words.videoStreamTitle)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Text(autoSummary)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private func knobRows(_ state: TVQuickSettingsDrawerState) -> some View {
        cycleRow(id: "tv.quickSettings.resolution", label: words.resolutionLabel, value: state.resolutionValue, step: stepResolution)
        cycleRow(id: "tv.quickSettings.frameRate", label: words.frameRateLabel, value: state.frameRateValue, step: stepFrameRate)
        cycleRow(id: "tv.quickSettings.hdr", label: words.hdrLabel, value: state.hdrValue, step: stepHdr)
        cycleRow(id: "tv.quickSettings.bitrate", label: words.bitrateLabel, value: state.bitrateValue, step: stepBitrate)
        cycleRow(id: "tv.quickSettings.pacing", label: words.framePacingLabel, value: state.pacingValue, step: stepPacing)
        cycleRow(id: "tv.quickSettings.codec", label: words.codecLabel, value: state.codecValue, step: stepCodec)
        cycleRow(id: "tv.quickSettings.color", label: words.colorLabel, value: state.colorValue, step: stepColor)
        cycleRow(
            id: "tv.quickSettings.displayStrategy",
            label: words.displayStrategyLabel,
            value: state.displayStrategyValue,
            step: stepDisplayStrategy
        )
        if !isMoonlight {
            cycleRow(
                id: "tv.quickSettings.sessionMode",
                label: words.sessionModeLabel,
                value: state.sessionModeValue,
                step: stepSessionMode
            )
        }
    }

    private func bitrateExplanationBlock(_ state: TVQuickSettingsDrawerState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            Text(state.bitrateExplanation)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
            Button(words.bitrateGuideTitle) { showBitrateGuide.toggle() }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            if showBitrateGuide {
                ForEach(state.guideLines, id: \.self) { line in
                    Text(line)
                        .font(DishFont.caption)
                        .foregroundStyle(DishTheme.muted)
                }
            }
        }
        .padding(.top, DishSpace.s2)
    }

    @ViewBuilder
    private func sessionActions(_ state: TVQuickSettingsDrawerState) -> some View {
        if hasLiveOverrides {
            Text(words.thisSessionScope)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
                .padding(.top, DishSpace.s2)
            if canSaveForGame, let onSaveForGame {
                Button(words.saveVideoForThisGame, action: onSaveForGame)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                    .accessibilityIdentifier("tv.quickSettings.saveForGame")
            }
            if let onSaveForPc {
                Button(words.saveVideoForThisPc, action: onSaveForPc)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                    .accessibilityIdentifier("tv.quickSettings.saveForPc")
            }
            Button(words.resetVideoToDefault, action: onReset)
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                .accessibilityIdentifier("tv.quickSettings.reset")
        } else if state.canResetVideoToAuto {
            Button(words.resetToAuto, action: resetVideoToAuto)
                .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                .accessibilityIdentifier("tv.quickSettings.reset")
        }
    }

    @ViewBuilder
    private func footerActions(hasPendingApply: Bool) -> some View {
        if hasPendingApply {
            HStack(spacing: DishSpace.s4) {
                Button(words.applyChangesAction, action: applyDraftNow)
                    .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                    .accessibilityIdentifier("tv.quickSettings.apply")
                Button(words.discardChangesAction, action: discardDraft)
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                    .accessibilityIdentifier("tv.quickSettings.discard")
            }
        } else {
            Button(words.done, action: requestDismiss)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.quickSettings.done")
        }
    }

    private func cycleRow(
        id: String,
        label: String,
        value: String,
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
                    .foregroundStyle(DishTheme.onSurface)
            }
        }
        .buttonStyle(TVRowButtonStyle())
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

    private func mutateDraft(_ mutate: (inout StreamQuickSettings) -> Void) {
        mutate(&draft)
        scheduleFastPath1DebounceIfEligible()
    }
}

private extension TVQuickSettingsDrawer {
    func scheduleFastPath1DebounceIfEligible() {
        onCancelDebounced?()
        pendingFastPath1Flush = false
        guard drawerState.isFastPath1Eligible else { return }
        let pending = draft.videoSettings
        if let onUpdateDebounced {
            pendingFastPath1Flush = true
            onUpdateDebounced { $0.videoSettings = pending }
        } else {
            onUpdate { $0.videoSettings = pending }
        }
    }

    func flushFastPath1OnDismiss() {
        guard pendingFastPath1Flush else { return }
        pendingFastPath1Flush = false
        if let onFlushDebounced {
            onFlushDebounced()
        } else {
            let pending = draft.videoSettings
            onUpdate { $0.videoSettings = pending }
        }
    }

    func requestDismiss() {
        if drawerState.hasPendingApply {
            if let onRequestDiscardConfirm {
                onRequestDiscardConfirm(
                    {
                        applyDraftNow()
                        onDismiss()
                    },
                    {
                        discardDraft()
                        onDismiss()
                    }
                )
            }
            return
        }
        flushFastPath1OnDismiss()
        onDismiss()
    }

    func applyDraftNow() {
        onCancelDebounced?()
        pendingFastPath1Flush = false
        let pending = draft.videoSettings
        onUpdate { $0.videoSettings = pending }
    }

    func discardDraft() {
        onCancelDebounced?()
        pendingFastPath1Flush = false
        draft = current
    }

    func resetVideoToAuto() {
        onCancelDebounced?()
        pendingFastPath1Flush = false
        draft.videoSettings = StreamQuickSettings.defaults.videoSettings
        let resetVideo = draft.videoSettings
        onUpdate { $0.videoSettings = resetVideo }
    }

    func stepResolution(_ delta: Int) {
        mutateDraft { $0.resolution = tvShiftedOption($0.resolution, by: delta, in: StreamResolutionPreset.allCases) }
    }

    func stepFrameRate(_ delta: Int) {
        mutateDraft { $0.frameRate = tvShiftedOption($0.frameRate, by: delta, in: gate.allowedFrameRates) }
    }

    func stepHdr(_ delta: Int) {
        mutateDraft { $0.hdr = tvShiftedOption($0.hdr, by: delta, in: gate.allowedHdrModes) }
    }

    func stepBitrate(_ delta: Int) {
        mutateDraft {
            let next = tvShiftedOption($0.bitrate, by: delta, in: StreamBitratePreset.allCases)
            $0.bitrate = next
            $0.bitrateMbps = next.mbps
        }
    }

    func stepPacing(_ delta: Int) {
        mutateDraft { $0.pacingMode = tvShiftedOption($0.pacingMode, by: delta, in: StreamPacingMode.allCases) }
    }

    func stepCodec(_ delta: Int) {
        mutateDraft { $0.codec = tvShiftedOption($0.codec, by: delta, in: gate.allowedCodecs) }
    }

    func stepColor(_ delta: Int) {
        mutateDraft { $0.color = tvShiftedOption($0.color, by: delta, in: gate.allowedColorModes) }
    }

    func stepDisplayStrategy(_ delta: Int) {
        mutateDraft {
            $0.displayStrategy = tvShiftedOption($0.displayStrategy, by: delta, in: StreamDisplayStrategyPreset.allCases)
        }
    }

    func stepSessionMode(_ delta: Int) {
        mutateDraft { $0.sessionMode = tvShiftedOption($0.sessionMode, by: delta, in: StreamSessionModePreset.allCases) }
    }
}
