// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// The Arrange editor over a play screen: the on-screen controller's skin,
/// layout and feel, each an intent on the store that keeps it. The
/// controller's page hosts the same editor in a sheet of its own.
struct PlayPadArrangeEditor: View {
    let state: PadArrangeState
    let done: @MainActor () -> Void

    @Environment(ControllersStore.self) private var controllersStore
    @Environment(PlaySessionStore.self) private var playStore

    var body: some View {
        PadArrangeView(
            state: state,
            selectSkin: controllersStore.setPadSkin,
            updateCluster: { cluster, layout in
                controllersStore.updatePadCluster(
                    skin: state.skin,
                    orientation: state.orientation,
                    cluster: cluster,
                    offsetX: layout.offsetX,
                    offsetY: layout.offsetY,
                    scale: layout.scale,
                    visible: layout.visible
                )
            },
            setOverlayOpacity: playStore.setPlayOverlayOpacity,
            setStickBehavior: playStore.setPadStickBehavior,
            setHapticsEnabled: playStore.setPadHapticsEnabled,
            reset: { controllersStore.resetPadArrange(skin: state.skin, orientation: state.orientation) },
            done: done
        )
    }
}

/// PadArrange overlay (D-73, D-80): reposition clusters via `Fingers.swift`
/// (`.onFingers` placed BEFORE `.position` so hit targets match visual chip
/// positions, tracking touch-began baseline offsets with zero quadratic
/// runaway), resize scale, show/hide optional clusters, switch skins, and
/// reset per `(skin, orientation)`.
struct PadArrangeView: View {
    let state: PadArrangeState
    let selectSkin: @MainActor (PadSkin) -> Void
    let updateCluster: @MainActor (PadCluster, PadClusterLayout) -> Void
    var setOverlayOpacity: @MainActor (Double) -> Void = { _ in }
    var setStickBehavior: @MainActor (PadStickBehavior) -> Void = { _ in }
    var setHapticsEnabled: @MainActor (Bool) -> Void = { _ in }
    let reset: @MainActor () -> Void
    let done: @MainActor () -> Void

    @State private var selectedCluster: PadCluster = .leftStick
    @State private var draft = PadArrangeDraft()

    var body: some View {
        ZStack {
            DishTheme.padArrangeScrim.ignoresSafeArea()
            VStack(spacing: DishSpace.s5) {
                topBar
                dragCanvas
                inspectorBar
            }
            .padding(DishSpace.page)
        }
        .onChange(of: state.orientation) { _, _ in draft.clear() }
        .onDisappear { commitDraft() }
    }

    private var topBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DishSpace.s4) {
                SectionEyebrow(title: state.title, color: DishTheme.primary)
                Spacer(minLength: DishSpace.s2)
                topBarControls
            }
            VStack(alignment: .leading, spacing: DishSpace.s3) {
                HStack(spacing: DishSpace.s4) {
                    SectionEyebrow(title: state.title, color: DishTheme.primary)
                    Spacer(minLength: DishSpace.s2)
                    Button(state.doneTitle, action: finishArrange)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                }
                HStack(spacing: DishSpace.s4) {
                    skinMenu
                    Button(state.resetTitle, action: resetArrange)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
            }
        }
    }

    private var topBarControls: some View {
        HStack(spacing: DishSpace.s4) {
            skinMenu
            Button(state.resetTitle, action: resetArrange)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            Button(state.doneTitle, action: finishArrange)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
    }

    private var skinMenu: some View {
        Menu {
            ForEach(state.skinOptions) { option in
                Button(option.title) { pickSkin(option.skin) }
            }
        } label: {
            Label(state.skinTitle, systemImage: DishSymbol.skin)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.onSurface)
                .padding(.horizontal, DishSpace.s6)
                .frame(height: DishSize.padRound)
                .background(Capsule().fill(DishTheme.surface))
        }
    }

    private var dragCanvas: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                    .fill(DishTheme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                            .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.contrastStroke)
                    )
                ForEach(PadCluster.allCases, id: \.self) { cluster in
                    clusterHandle(cluster, in: size)
                }
            }
        }
    }

    private func clusterHandle(_ cluster: PadCluster, in canvas: CGSize) -> some View {
        let layout = displayedLayout(for: cluster)
        let origin = arrangeDefaultPosition(for: cluster, in: canvas, orientation: state.orientation)
        let placement = arrangeChipPlacement(
            cluster: cluster,
            layout: layout,
            origin: origin,
            canvas: canvas,
            drag: draft.session
        )
        return PadArrangeChip(
            title: state.title(for: cluster),
            selected: selectedCluster == cluster,
            visible: layout.visible,
            scale: CGFloat(layout.scale)
        )
        .offset(placement.liveOffset)
        .onFingers(Capsule()) { change in
            handleFingers(cluster: cluster, change: change)
        }
        .position(placement.anchor)
    }

    private var inspectorBar: some View {
        let layout = displayedLayout(for: selectedCluster)
        return VStack(alignment: .leading, spacing: DishSpace.s4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DishSpace.s6) {
                    inspectorTitle
                    sizeSlider(layout: layout)
                    visibilityToggle(layout: layout)
                }
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    HStack(spacing: DishSpace.s4) {
                        inspectorTitle
                        Spacer(minLength: DishSpace.s2)
                        visibilityToggle(layout: layout)
                    }
                    sizeSlider(layout: layout)
                }
            }
            overlayPreferencesBar
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous).fill(DishTheme.surface))
    }

    private var overlayPreferencesBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DishSpace.s6) {
                opacitySlider
                stickModePicker
                hapticsToggle
            }
            VStack(alignment: .leading, spacing: DishSpace.s3) {
                opacitySlider
                HStack(spacing: DishSpace.s4) {
                    stickModePicker
                    Spacer(minLength: DishSpace.s2)
                    hapticsToggle
                }
            }
        }
    }

    private var opacitySlider: some View {
        HStack(spacing: DishSpace.s4) {
            Text(state.opacityLabel)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
            Slider(
                value: Binding(
                    get: { state.overlayOpacity },
                    set: { setOverlayOpacity($0) }
                ),
                in: OverlayOpacityBounds.minOpacity ... OverlayOpacityBounds.maxOpacity
            )
            .frame(maxWidth: DishSize.mouseColumn)
        }
    }

    private var stickModePicker: some View {
        Picker(
            state.stickModeLabel,
            selection: Binding(get: { state.stickBehavior }, set: { setStickBehavior($0) })
        ) {
            Text(state.stickFloatingTitle).tag(PadStickBehavior.floatingTethered)
            Text(state.stickFixedTitle).tag(PadStickBehavior.fixedAnchored)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: DishSize.mouseColumn)
    }

    private var hapticsToggle: some View {
        Toggle(
            state.feedbackLabel,
            isOn: Binding(get: { state.hapticsEnabled }, set: { setHapticsEnabled($0) })
        )
        .font(DishFont.detail)
        .foregroundStyle(DishTheme.onSurface)
        .fixedSize()
    }

    private var inspectorTitle: some View {
        Text(state.title(for: selectedCluster))
            .font(DishFont.headline)
            .foregroundStyle(DishTheme.onSurface)
            .lineLimit(1)
    }

    private func sizeSlider(layout: PadClusterLayout) -> some View {
        HStack(spacing: DishSpace.s4) {
            Text(state.sizeLabel)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
            Slider(
                value: Binding(
                    get: { layout.scale },
                    set: { applyScale($0) }
                ),
                in: PadClusterLayout.minScale ... PadClusterLayout.maxScale,
                onEditingChanged: { editing in
                    if !editing {
                        commitDraft()
                    }
                }
            )
            .frame(maxWidth: DishSize.mouseColumn)
        }
    }

    @ViewBuilder
    private func visibilityToggle(layout: PadClusterLayout) -> some View {
        if selectedCluster.isOptional {
            Button(layout.visible ? state.hideTitle : state.showTitle) {
                toggleVisibility(of: layout)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
    }

    private func displayedLayout(for cluster: PadCluster) -> PadClusterLayout {
        draft.displayedLayout(for: cluster, committed: state.arrangement.layout(for: cluster))
    }

    private func applyScale(_ newScale: Double) {
        let committed = state.arrangement.layout(for: selectedCluster)
        draft.updateScale(cluster: selectedCluster, scale: newScale, committed: committed)
    }

    private func toggleVisibility(of layout: PadClusterLayout) {
        commitDraft()
        var updated = layout
        updated.visible.toggle()
        updateCluster(selectedCluster, updated)
    }

    private func handleFingers(cluster: PadCluster, change: FingerChange) {
        if let active = draft.session, active.cluster != cluster {
            return
        }
        let lead = leadFinger(change.fingers)
        if lead != nil, selectedCluster != cluster {
            commitDraft()
            selectedCluster = cluster
        }
        let committed = state.arrangement.layout(for: cluster)
        if let pending = draft.handleDrag(cluster: cluster, lead: lead, committed: committed) {
            updateCluster(pending.cluster, pending.layout)
        }
    }

    private func commitDraft() {
        if let pending = draft.commit() {
            updateCluster(pending.cluster, pending.layout)
        }
    }

    private func pickSkin(_ skin: PadSkin) {
        commitDraft()
        selectSkin(skin)
    }

    private func resetArrange() {
        draft.clear()
        reset()
    }

    private func finishArrange() {
        commitDraft()
        done()
    }
}

private struct PadArrangeChip: View {
    let title: String
    let selected: Bool
    let visible: Bool
    let scale: CGFloat

    var body: some View {
        Text(title)
            .font(DishFont.detail)
            .lineLimit(1)
            .foregroundStyle(DishTheme.onSurface)
            .padding(.horizontal, DishSpace.s5)
            .padding(.vertical, DishSpace.s3)
            .background(Capsule().fill(DishTheme.surfaceDim))
            .overlay(Capsule().strokeBorder(arrangeBorderColor(selected: selected), lineWidth: DishSize.padStroke))
            .scaleEffect(scale)
            .opacity(controlOpacity(enabled: visible))
    }
}
