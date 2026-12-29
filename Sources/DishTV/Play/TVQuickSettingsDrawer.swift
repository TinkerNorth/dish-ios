// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Trailing `380 pt` (`TVMetrics.drawerWidth`) slide-over Video Stream Quick
/// Settings drawer over live video (`D-97`, `D-103`, `D-110`, `NAV-TVOS-8`):
/// - Strictly Video knobs ONLY (zero audio controls; hides Session mode on Moonlight)
/// - Staged `draft` with 350 ms Fast Path 1 debounce flushed cleanly on dismiss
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
    let onReset: @MainActor () -> Void
    var onSaveForGame: (@MainActor () -> Void)?
    var onSaveForPc: (@MainActor () -> Void)?
    let onDismiss: @MainActor () -> Void

    @State private var draft: StreamQuickSettings
    @State private var debounceTask: Task<Void, Never>?
    @State private var pendingFastPath1Flush = false
    @State private var showBitrateGuide = false
    @State private var confirmDiscardPending = false

    private let words = L10n.app

    package init(
        current: StreamQuickSettings,
        display: ScreenDisplayMetrics = ScreenDisplayMetrics(),
        capabilities: StreamCapabilityGate? = nil,
        isMoonlight: Bool = false,
        hasLiveOverrides: Bool = false,
        canSaveForGame: Bool = false,
        onUpdate: @escaping @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void,
        onReset: @escaping @MainActor () -> Void,
        onSaveForGame: (@MainActor () -> Void)? = nil,
        onSaveForPc: (@MainActor () -> Void)? = nil,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.current = current
        self.display = display
        self.capabilities = capabilities
        self.isMoonlight = isMoonlight
        self.hasLiveOverrides = hasLiveOverrides
        self.canSaveForGame = canSaveForGame
        self.onUpdate = onUpdate
        self.onReset = onReset
        self.onSaveForGame = onSaveForGame
        self.onSaveForPc = onSaveForPc
        self.onDismiss = onDismiss
        _draft = State(initialValue: current)
    }

    private var gate: StreamCapabilityGate {
        capabilities ?? StreamCapabilityGate.resolve(display: display)
    }

    private var hasPendingApply: Bool {
        guard draft.videoSettings != current.videoSettings else { return false }
        if isMoonlight {
            return true
        }
        let fastPath = StreamReconfigureFastPath.classify(from: current, to: draft, isSatellite: true)
        return fastPath == .fastPath2 || fastPath == .fastPath3
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    knobRows
                    bitrateExplanationBlock
                    sessionActions
                }
            }
            footerActions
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
            if !hasPendingApply, !pendingFastPath1Flush {
                draft = updated
            }
        }
        .onDisappear(perform: flushFastPath1OnDismiss)
        .confirmationDialog(
            words.discardPendingChangesTitle,
            isPresented: $confirmDiscardPending,
            titleVisibility: .visible
        ) {
            Button(words.applyChangesAction) {
                applyDraftNow()
                onDismiss()
            }
            Button(words.discardChangesAction, role: .destructive) {
                discardDraft()
                onDismiss()
            }
            Button(words.cancel, role: .cancel) {}
        } message: {
            Text(words.discardPendingChangesMessage)
        }
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.quickSettingsDrawer")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(words.videoStreamTitle)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Text(StreamSettingsFormatting.resolvedAutoSummary(display: display, words: words))
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
                .lineLimit(2)
        }
    }

    @ViewBuilder private var knobRows: some View {
        cycleRow(
            id: "tv.quickSettings.resolution",
            label: words.resolutionLabel,
            value: StreamSettingsFormatting.resolutionLabel(draft.resolution, words: words),
            step: stepResolution
        )
        cycleRow(
            id: "tv.quickSettings.frameRate",
            label: words.frameRateLabel,
            value: StreamSettingsFormatting.frameRateLabel(draft.frameRate, words: words),
            step: stepFrameRate
        )
        cycleRow(
            id: "tv.quickSettings.hdr",
            label: words.hdrLabel,
            value: StreamSettingsFormatting.hdrLabel(draft.hdr, words: words),
            step: stepHdr
        )
        cycleRow(
            id: "tv.quickSettings.bitrate",
            label: words.bitrateLabel,
            value: StreamSettingsFormatting.bitrateLabel(draft.bitrate, explicitMbps: draft.bitrateMbps, words: words),
            step: stepBitrate
        )
        cycleRow(
            id: "tv.quickSettings.pacing",
            label: words.framePacingLabel,
            value: StreamSettingsFormatting.pacingLabel(draft.pacingMode, words: words),
            step: stepPacing
        )
        cycleRow(
            id: "tv.quickSettings.codec",
            label: words.codecLabel,
            value: StreamSettingsFormatting.codecLabel(draft.codec, words: words),
            step: stepCodec
        )
        cycleRow(
            id: "tv.quickSettings.color",
            label: words.colorLabel,
            value: StreamSettingsFormatting.colorLabel(draft.color),
            step: stepColor
        )
        cycleRow(
            id: "tv.quickSettings.displayStrategy",
            label: words.displayStrategyLabel,
            value: StreamSettingsFormatting.displayStrategyLabel(draft.displayStrategy, words: words),
            step: stepDisplayStrategy
        )
        if !isMoonlight {
            cycleRow(
                id: "tv.quickSettings.sessionMode",
                label: words.sessionModeLabel,
                value: StreamSettingsFormatting.sessionModeLabel(draft.sessionMode, words: words),
                step: stepSessionMode
            )
        }
    }

    private var bitrateExplanationText: String {
        let dim = draft.resolution.dimensions ?? (display.widthPx, display.heightPx)
        let fps = draft.frameRate.fps ?? display.maxFps
        let hdrOn = draft.hdr == .on || (draft.hdr == .auto && display.supportsHdr10Display)
        let autoRange = SatelliteAutoBitrateRange.estimate(width: dim.0, height: dim.1, fps: fps, hdr10: hdrOn)
        return StreamSettingsFormatting.bitrateExplanation(
            preset: draft.bitrate,
            explicitMbps: draft.bitrateMbps,
            isSatellite: !isMoonlight,
            autoRange: autoRange,
            words: words
        )
    }

    private var bitrateExplanationBlock: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            Text(bitrateExplanationText)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
            Button(words.bitrateGuideTitle) { showBitrateGuide.toggle() }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            if showBitrateGuide {
                ForEach(StreamSettingsFormatting.bitrateGuideTiers(words: words)) { row in
                    let line = "\(row.label): \(row.detail)"
                    Text(line)
                        .font(DishFont.caption)
                        .foregroundStyle(DishTheme.muted)
                }
            }
        }
        .padding(.top, DishSpace.s2)
    }

    @ViewBuilder private var sessionActions: some View {
        if hasLiveOverrides {
            Text(words.thisSessionScope)
                .font(DishFont.caption)
                .foregroundStyle(DishTheme.muted)
                .padding(.top, DishSpace.s2)
            if canSaveForGame, let onSaveForGame {
                Button(words.saveForThisGame, action: onSaveForGame)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                    .accessibilityIdentifier("tv.quickSettings.saveForGame")
            }
            if let onSaveForPc {
                Button(words.saveForThisPc, action: onSaveForPc)
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                    .accessibilityIdentifier("tv.quickSettings.saveForPc")
            }
            Button(words.resetToDefault, action: onReset)
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                .accessibilityIdentifier("tv.quickSettings.reset")
        } else if draft.videoSettings != StreamQuickSettings.defaults.videoSettings {
            Button(words.resetToAuto, action: resetVideoToAuto)
                .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                .accessibilityIdentifier("tv.quickSettings.reset")
        }
    }

    @ViewBuilder private var footerActions: some View {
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
        debounceTask?.cancel()
        pendingFastPath1Flush = false
        guard !isMoonlight, draft.videoSettings != current.videoSettings else { return }
        let fastPath = StreamReconfigureFastPath.classify(from: current, to: draft, isSatellite: true)
        guard fastPath == .fastPath1 else { return }
        let pending = draft.videoSettings
        pendingFastPath1Flush = true
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            pendingFastPath1Flush = false
            onUpdate { $0.videoSettings = pending }
        }
    }

    func flushFastPath1OnDismiss() {
        debounceTask?.cancel()
        debounceTask = nil
        if pendingFastPath1Flush {
            pendingFastPath1Flush = false
            let pending = draft.videoSettings
            onUpdate { $0.videoSettings = pending }
        }
    }

    func requestDismiss() {
        if hasPendingApply {
            confirmDiscardPending = true
            return
        }
        flushFastPath1OnDismiss()
        onDismiss()
    }

    func applyDraftNow() {
        debounceTask?.cancel()
        pendingFastPath1Flush = false
        let pending = draft.videoSettings
        onUpdate { $0.videoSettings = pending }
    }

    func discardDraft() {
        debounceTask?.cancel()
        pendingFastPath1Flush = false
        draft = current
    }

    func resetVideoToAuto() {
        debounceTask?.cancel()
        pendingFastPath1Flush = false
        draft.videoSettings = StreamQuickSettings.defaults.videoSettings
        let resetVideo = draft.videoSettings
        onUpdate { $0.videoSettings = resetVideo }
    }

    func stepResolution(_ delta: Int) {
        mutateDraft { $0.resolution = shiftedCase($0.resolution, by: delta, in: StreamResolutionPreset.allCases) }
    }

    func stepFrameRate(_ delta: Int) {
        mutateDraft { $0.frameRate = shiftedCase($0.frameRate, by: delta, in: gate.allowedFrameRates) }
    }

    func stepHdr(_ delta: Int) {
        mutateDraft { $0.hdr = shiftedCase($0.hdr, by: delta, in: gate.allowedHdrModes) }
    }

    func stepBitrate(_ delta: Int) {
        mutateDraft {
            let next = shiftedCase($0.bitrate, by: delta, in: StreamBitratePreset.allCases)
            $0.bitrate = next
            $0.bitrateMbps = next.mbps
        }
    }

    func stepPacing(_ delta: Int) {
        mutateDraft { $0.pacingMode = shiftedCase($0.pacingMode, by: delta, in: StreamPacingMode.allCases) }
    }

    func stepCodec(_ delta: Int) {
        mutateDraft { $0.codec = shiftedCase($0.codec, by: delta, in: gate.allowedCodecs) }
    }

    func stepColor(_ delta: Int) {
        mutateDraft { $0.color = shiftedCase($0.color, by: delta, in: gate.allowedColorModes) }
    }

    func stepDisplayStrategy(_ delta: Int) {
        mutateDraft { $0.displayStrategy = shiftedCase($0.displayStrategy, by: delta, in: StreamDisplayStrategyPreset.allCases) }
    }

    func stepSessionMode(_ delta: Int) {
        mutateDraft { $0.sessionMode = shiftedCase($0.sessionMode, by: delta, in: StreamSessionModePreset.allCases) }
    }

    func shiftedCase<T: Equatable>(_ value: T, by delta: Int, in all: [T]) -> T {
        guard !all.isEmpty else { return value }
        let idx = all.firstIndex(of: value) ?? 0
        let count = all.count
        return all[((idx + delta) % count + count) % count]
    }
}
